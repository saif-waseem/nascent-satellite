import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Bind Flutter to the native default app on Android. Keep one initialization
/// in flight even if a screen is recreated or the caller times out.
class FirebaseStartup {
  static final shared = FirebaseStartup();
  final Future<FirebaseOptions> Function(FirebaseOptions? options) _initialize;
  final bool _android;
  Future<FirebaseOptions>? _pending;

  FirebaseStartup({
    Future<FirebaseOptions> Function(FirebaseOptions?)? initialize,
    bool? android,
  }) : _initialize = initialize ?? _bind,
       _android =
           android ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static Future<FirebaseOptions> _bind(FirebaseOptions? options) async {
    for (final app in Firebase.apps) {
      if (app.name == '[DEFAULT]') return app.options;
    }
    return (await Firebase.initializeApp(options: options)).options;
  }

  Future<void> ensure(FirebaseOptions expected) async {
    final task = _pending ??= Future.sync(
      () => _initialize(_android ? null : expected),
    );
    final FirebaseOptions app;
    try {
      app = await task;
    } catch (_) {
      if (identical(task, _pending)) _pending = null;
      rethrow;
    }
    // Android variants have independent application IDs under the same project.
    if (app.projectId != expected.projectId ||
        (!_android && app.appId != expected.appId)) {
      throw StateError('إعدادات Firebase لا تطابق التطبيق');
    }
  }
}
