import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_health/firebase_startup.dart';

void main() {
  const config = FirebaseOptions(
    projectId: 'shop',
    appId: 'dart-app',
    messagingSenderId: 'demo',
    apiKey: 'fixture',
  );
  const android = FirebaseOptions(
    projectId: 'shop',
    appId: 'android-app',
    messagingSenderId: 'demo',
    apiKey: 'fixture',
  );
  test('concurrent Android callers use the native default once', () async {
    final finish = Completer<FirebaseOptions>();
    var calls = 0;
    final startup = FirebaseStartup(
      android: true,
      initialize: (options) {
        expect(options, isNull);
        calls++;
        return finish.future;
      },
    );
    final both = Future.wait([startup.ensure(config), startup.ensure(config)]);
    finish.complete(android);
    await both;
    await startup.ensure(config);
    expect(calls, 1);
  });
  test(
    'can retry a failed startup and never accepts an unrelated project',
    () async {
      var calls = 0;
      final startup = FirebaseStartup(
        android: true,
        initialize: (_) async {
          if (++calls == 1) throw StateError('unavailable');
          return android;
        },
      );
      await expectLater(startup.ensure(config), throwsStateError);
      await startup.ensure(config);
      await expectLater(
        startup.ensure(config.copyWith(projectId: 'unrelated')),
        throwsStateError,
      );
      expect(calls, 2);
    },
  );
  test(
    'desktop passes its explicit options and checks the application',
    () async {
      final startup = FirebaseStartup(
        android: false,
        initialize: (options) async {
          expect(options, same(config));
          return options!;
        },
      );
      await startup.ensure(config);
      await expectLater(startup.ensure(android), throwsStateError);
    },
  );
}
