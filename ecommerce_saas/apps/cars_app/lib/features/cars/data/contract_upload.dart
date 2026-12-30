import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';
import '../../../../core/models/sync_queue_item.dart';
import '../../../../core/services/local_db_service.dart';

typedef PushContract =
    Future<void> Function(
      String shop,
      String id,
      CarContractModel? data,
      String operation,
    );

class ContractProgress {
  final int pending, completed;
  final bool waiting;
  const ContractProgress(this.pending, this.completed, this.waiting);
}

/// A write-ahead journal. A crash between the two box writes is recovered
/// before displaying contracts. Never remove an entry before acknowledgement.
class ContractUpload {
  final String shop;
  final PushContract push;
  final bool Function() allowed;
  final progress = ValueNotifier(const ContractProgress(0, 0, false));
  final _jobs = LocalDbService.getBox<SyncQueueItem>('sync_queue');
  final _rows = LocalDbService.getBox<CarContractModel>('car_contracts');
  int _generation = 0;
  int get generation => _generation;
  Future<void> whileIdle(int expected, Future<void> Function() apply) =>
      _serial(() async {
        if (!_active || expected != _generation || jobs.isNotEmpty) {
          throw StateError('local edits pending');
        }
        await apply();
      });
  Timer? _timer;
  bool _closed = false, _running = false, _again = false;
  bool get active => _active;
  bool get _active => !_closed && allowed();
  Future<void> _tail = Future.value();

  ContractUpload(this.shop, this.push, this.allowed);
  Iterable<SyncQueueItem> get jobs => _jobs.values.where(
    (job) =>
        job.data['tenantId'] == shop &&
        job.collectionPath == 'car_contracts/${job.id}',
  );
  bool pending(String id) => jobs.any((job) => job.id == id);
  Future<void> _serial(Future<void> Function() task) {
    final next = _tail.then((_) => task());
    _tail = next.catchError((Object _) {});
    return next;
  }

  void _report({bool waiting = false, int acknowledged = 0}) {
    if (_closed) return;
    final before = progress.value;
    final remaining = jobs.length;
    progress.value = ContractProgress(
      remaining,
      before.pending == 0 ? 0 : before.completed + acknowledged,
      waiting,
    );
  }

  Future<void> _apply(SyncQueueItem item) async {
    final owner = _rows.get(item.id)?.tenantId;
    if (item.data['tenantId'] != shop ||
        (owner != null && owner != shop) ||
        item.id != item.data['id']) {
      throw StateError('عقد غير مطابق للمتجر');
    }
    if (item.action == SyncAction.delete) {
      await _rows.delete(item.id);
    } else {
      await _rows.put(item.id, CarContractModel.fromJson(item.data));
    }
  }

  Future<void> recover() => _serial(() async {
    if (!_active) return;
    for (final item in jobs.toList()) {
      await _apply(item);
    }
    await _rows.flush();
    _report();
  });

  Future<void> save(List<SyncQueueItem> items) async {
    await _serial(() async {
      if (!_active ||
          items.any(
            (i) =>
                i.data['tenantId'] != shop ||
                i.id != i.data['id'] ||
                i.collectionPath != 'car_contracts/${i.id}' ||
                (_rows.get(i.id)?.tenantId ?? shop) != shop,
          )) {
        throw StateError('تعذّر الحفظ لهذا المتجر');
      }
      _generation++;
      await _jobs.addAll(items);
      await _jobs.flush();
      for (final item in items) {
        await _apply(item);
      }
      await _rows.flush();
      _report();
    });
    unawaited(drain());
  }

  Future<void> drain() async {
    if (!_active) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _timer?.cancel();
    try {
      do {
        _again = false;
        await _tail;
        if (!_active) return;
        _report();
        for (final item in jobs.toList()) {
          if (!_active) return;
          final row = item.action == SyncAction.delete
              ? null
              : CarContractModel.fromJson(item.data);
          if (item.data['id'] != item.id ||
              (_rows.get(item.id)?.tenantId ?? shop) != shop) {
            throw StateError('عقد من متجر آخر');
          }
          final key = item.key;
          await push(
            shop,
            item.id,
            row,
            item.data['_operation'] as String,
          ).timeout(const Duration(seconds: 30));
          if (!_active) return;
          await _serial(() async {
            if (!_active || !identical(_jobs.get(key), item)) return;
            await _jobs.delete(key);
            await _jobs.flush();
            _report(acknowledged: 1);
          });
        }
      } while (_again && _active);
    } catch (_) {
      _report(waiting: true);
    } finally {
      _running = false;
      if (_active && jobs.isNotEmpty) {
        _timer = Timer(const Duration(seconds: 15), drain);
      }
    }
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    progress.dispose();
  }
}
