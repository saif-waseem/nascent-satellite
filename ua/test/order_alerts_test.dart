import 'package:gd_health/order_alerts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('separate admin, buyer, tenant and account identifiers', () {
    final fields = {
      OrderAlerts.field('shop'),
      OrderAlerts.field('shop', 'shop_1'),
      OrderAlerts.field('shop', 'shop_2'),
      OrderAlerts.field('other', 'shop_1'),
    };
    expect(fields.length, 4);
    expect(
      fields.every((s) => RegExp(r'^gd[ab][0-9a-f]{64}$').hasMatch(s)),
      true,
    );
    expect(() => OrderAlerts.field(''), throwsArgumentError);
  });
  test('switch and logout rebind once, then cancel', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('gd/orders');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    await OrderAlerts.watch('shop', 'shop_1');
    await OrderAlerts.watch('shop', 'shop_1');
    await OrderAlerts.watch('shop', 'shop_2');
    await OrderAlerts.watch('');
    expect(calls.map((c) => c.method), ['watch', 'watch', 'clear']);
    expect(calls[0].arguments['field'], isNot(calls[1].arguments['field']));
  });
}
