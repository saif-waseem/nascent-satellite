import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';
import 'gd_health.dart';

typedef VersionJson = Map<String, dynamic>;

class VersionService {
  static Future<VersionJson> request(VersionJson data, {String? token}) async {
    const host = String.fromEnvironment(
      'SUPABASE_URL',
      defaultValue: 'https://axcdhxubqzbzjpbhyvvf.supabase.co',
    );
    final client = http.Client();
    try {
      final response = await client
          .post(
            Uri.parse('$host/functions/v1/device-versions'),
            headers: {
              'Content-Type': 'application/json',
              'apikey': const String.fromEnvironment(
                'SUPABASE_ANON_KEY',
                defaultValue: Health.key,
              ),
              if (token != null) 'x-firebase-token': token,
            },
            body: jsonEncode(data),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200)
        throw StateError('version report ${response.statusCode}');
      return jsonDecode(utf8.decode(response.bodyBytes)) as VersionJson;
    } finally {
      client.close();
    }
  }

  static Future<VersionJson> read() async {
    final package = await PackageInfo.fromPlatform();
    final build = int.parse(package.buildNumber);
    if (build <= 0 || package.version.isEmpty)
      throw StateError('Missing build');
    final patches = await compute(_patches, 0);
    return {
      'version': package.version,
      'build': build,
      'platform': defaultTargetPlatform.name,
      ...patches,
    };
  }

  static Future<VersionJson> _patches(int _) async {
    int? current, next;
    try {
      final updater = ShorebirdUpdater();
      if (updater.isAvailable) {
        current = (await updater.readCurrentPatch())?.number ?? 0;
        next = (await updater.readNextPatch())?.number ?? 0;
      }
    } catch (_) {
      /* Unknown is distinct from an unpatched release. */
    }
    return {'current': current, 'next': next};
  }

  static final reporter = VersionReporter(read);
  static void heartbeat(
    String module,
    String shop, {
    String? device,
    Future<String?> Function()? token,
  }) {
    if (!kReleaseMode ||
        kIsWeb ||
        ![
          TargetPlatform.android,
          TargetPlatform.windows,
        ].contains(defaultTargetPlatform))
      return;
    unawaited(
      reporter.send(module, shop, (state) async {
        final data = await request({
          ...state,
          if (device != null) 'device': device,
        }, token: await token?.call());
        if (data['allowed'] != true) throw StateError('report rejected');
      }),
    );
  }
}

// In-process only. Never put a seat credential or Firebase token on disk.
class VersionReporter {
  final Future<VersionJson> Function() read;
  final DateTime Function() clock;
  VersionReporter(this.read, {this.clock = DateTime.now});
  final _busy = <String>{};
  final _attempt = <String, DateTime>{}, _sent = <String, DateTime>{};
  final _last = <String, String>{};
  Future<void> send(
    String module,
    String shop,
    Future<void> Function(VersionJson) post,
  ) async {
    final key = '$module/$shop';
    final now = clock();
    if (shop.isEmpty ||
        _busy.contains(key) ||
        _attempt[key]?.isAfter(now) == true)
      return;
    _busy.add(key);
    _attempt[key] = now.add(const Duration(seconds: 45));
    try {
      final info = await read().timeout(const Duration(seconds: 7));
      final signature = jsonEncode(info);
      if (signature == _last[key] && _sent[key]!.isAfter(now)) return;
      await post({
        'action': 'report',
        'module': module,
        'tenant': shop,
        ...info,
      }).timeout(const Duration(seconds: 15));
      _last[key] = signature;
      _sent[key] = now.add(const Duration(hours: 6));
    } catch (_) {
      _attempt[key] = now.add(const Duration(minutes: 10));
    } finally {
      _busy.remove(key);
    }
  }
}
