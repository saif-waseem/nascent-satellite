import 'dart:async';
import 'dart:convert';
import 'package:gd_lan/device_seat.dart';
import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/services/local_db_service.dart';
import '../../../../core/services/supabase_config.dart';
import 'contract_upload.dart';

String revisionKey(String shop, String? id) => jsonEncode([shop, id]);

/// Broadcasts are hints only. Every page must pass the server seat check.
class ContractMirror {
  final ContractUpload session;
  final Future<CarContractModel> Function(Map<String, dynamic>) decode;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
  request;
  final revisions = LocalDbService.getBox<int>('cars_revisions');
  final rows = LocalDbService.getBox<CarContractModel>('car_contracts');
  RealtimeChannel? _channel;
  Timer? _retry, _hint;
  bool _busy = false, _closed = false, _again = false;
  String get shop => session.shop;
  ContractMirror(
    this.session,
    this.decode, {
    this.request = DeviceSeat.carsSync,
  });
  void start() {
    session.progress.addListener(_changed);
    unawaited(refresh());
  }

  void _changed() {
    if (session.progress.value.pending == 0) _wake();
  }

  void _wake() {
    if (_closed || _hint?.isActive == true) return;
    _hint = Timer(const Duration(seconds: 2), refresh);
  }

  void _subscribe(String topic) {
    if (_channel != null || _closed) return;
    final client = SupabaseConfig.safeClient;
    if (client == null) return;
    _channel = client.channel('cars-$topic');
    _channel!.onBroadcast(event: 'refresh', callback: (_) => _wake()).subscribe(
      (state, _) {
        if (state == RealtimeSubscribeStatus.subscribed) _wake();
      },
    );
  }

  Future<void> refresh() async {
    if (_closed || !session.active) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    _retry?.cancel();
    var delay = const Duration(minutes: 5);
    try {
      final generation = session.generation;
      final key = revisionKey(shop, null);
      var after = revisions.get(key) ?? 0;
      while (!_closed && session.active) {
        if (session.jobs.isNotEmpty || session.generation != generation) {
          delay = const Duration(seconds: 30);
          return;
        }
        final page = await request(shop, {'op': 'pull', 'after': after});
        if (_closed || !session.active) return;
        _subscribe(page['topic'] as String);
        final entries = page['rows'] as List;
        if (entries.isEmpty) return;
        for (final item in entries) {
          if (_closed || !session.active) return;
          final revision = item['revision'] as int;
          final id = item['id'] as String;
          final body = item['body'];
          if (revision <= after ||
              id.isEmpty ||
              id.contains('/') ||
              (body != null &&
                  (body['tenantId'] != shop || body['id'] != id))) {
            throw StateError('invalid page');
          }
          final row = body == null
              ? null
              : await decode(Map<String, dynamic>.from(body as Map));
          await session.whileIdle(generation, () async {
            if (_closed ||
                (rows.get(id)?.tenantId ?? shop) != shop ||
                (row != null && (row.id != id || row.tenantId != shop))) {
              throw StateError('invalid shop');
            }
            await revisions.put(revisionKey(shop, id), revision);
            if (row == null) {
              await rows.delete(id);
            } else {
              await rows.put(id, row);
            }
          });
          after = revision;
        }
        await rows.flush();
        await revisions.put(key, after);
        await revisions.flush();
        if (page['more'] != true) return;
      }
    } catch (_) {
      delay = const Duration(minutes: 1);
    } finally {
      _busy = false;
      if (!_closed && session.active) {
        _retry = Timer(delay, refresh);
        if (_again) {
          _again = false;
          _wake();
        }
      }
    }
  }

  void dispose() {
    _closed = true;
    session.progress.removeListener(_changed);
    _hint?.cancel();
    _retry?.cancel();
    final channel = _channel;
    if (channel != null) SupabaseConfig.safeClient?.removeChannel(channel);
  }
}
