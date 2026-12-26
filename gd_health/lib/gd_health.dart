import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class Health {
  static const key = 'sb_publishable_wVnAoc2K3TewY6Wpb0-D4Q_fX94VBMH';
  static final endpoint = Uri.parse(
    'https://axcdhxubqzbzjpbhyvvf.supabase.co/functions/v1/app-health',
  );
  static String _app = '';
  static int _build = 0;
  static bool _online = false;
  static final _recent = <String, DateTime>{};
  static void install(String app, int build, {bool online = false}) {
    if (_app.isNotEmpty) return;
    _app = app;
    _build = build;
    _online = online;
    final old = FlutterError.onError;
    FlutterError.onError = (details) {
      record('framework');
      old?.call(details);
    };
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final previous = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      record('uncaught');
      return previous?.call(error, stack) ?? false;
    };
  }

  static void permitCloud(bool enabled) {
    _online = enabled;
  }

  static void record(String category) {
    if (_app.isEmpty) return;
    final now = DateTime.now();
    if (now.difference(_recent[category] ?? DateTime(2000)).inMinutes < 15)
      return;
    _recent[category] = now;
    unawaited(_report(category, _online));
  }

  static Future<void> _report(String category, bool send) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'gd.lastFault',
        jsonEncode({
          'category': category,
          'time': DateTime.now().toUtc().toIso8601String(),
          'build': _build,
        }),
      );
      if (!send || !_online || kDebugMode) return;
      final platform = defaultTargetPlatform.name.toLowerCase();
      await request({
        'action': 'report',
        'app': _app,
        'category': category,
        'build': _build,
        'platform': ['windows', 'android', 'ios', 'macos'].contains(platform)
            ? platform
            : 'other',
      });
    } catch (_) {
      /* Diagnostics must never interrupt application work. */
    }
  }

  static Future<dynamic> request(
    Map<String, dynamic> data, {
    String? token,
  }) async {
    final response = await http
        .post(
          endpoint,
          headers: {
            'apikey': key,
            'Content-Type': 'application/json',
            if (token != null) 'x-firebase-token': token,
          },
          body: jsonEncode(data),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200)
      throw StateError('تعذّر الاتصال بمركز التنبيهات');
    return jsonDecode(response.body);
  }
}
