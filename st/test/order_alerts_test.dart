import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_health/order_alerts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('gd/orders');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() async {
    await OrderAlerts.watch('');
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });
  test(
    'retry unconfirmed registration, keep accepted binding and renew after auth change',
    () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async => ++calls > 1);
      await OrderAlerts.watch('shop');
      await OrderAlerts.watch('shop');
      await OrderAlerts.watch('shop');
      expect(calls, 2);
      await OrderAlerts.watch('shop', null, true);
      expect(calls, 3);
    },
  );
  test('delayed registration cannot restore a signed out account', () async {
    final gate = Completer<bool>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (calls.length == 1) return gate.future;
      return true;
    });
    final pending = OrderAlerts.watch('one');
    await Future<void>.delayed(Duration.zero);
    await OrderAlerts.watch('');
    gate.complete(true);
    await pending;
    await OrderAlerts.watch('one');
    expect(calls, ['watch', 'clear', 'watch']);
  });
  test(
    'scope differs by tenant, buyer and admin and contains no raw phone',
    () {
      expect({
        OrderAlerts.field('one'),
        OrderAlerts.field('two'),
        OrderAlerts.field('one', 'one_555'),
        OrderAlerts.field('one', 'one_777'),
      }, hasLength(4));
      expect(
        OrderAlerts.field('one', 'one_555'),
        matches(RegExp(r'^gdb[0-9a-f]{64}$')),
      );
    },
  );
}
