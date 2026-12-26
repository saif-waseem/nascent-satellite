import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:super_admin/core/services/super_admin_firestore_service.dart';

void main() {
  test(
    'capacity change preserves code, expiry, other subscription and fails stale saves',
    () async {
      final db = FakeFirebaseFirestore();
      final doc = db.collection('tenants').doc('shop');
      await doc.set({
        'name': 'test',
        'isActive': true,
        'posTier': 'A',
        'posDeviceLimit': 1,
        'isPosEnabled': true,
        'posActivationCode': 'fixture',
        'posExpiryDate': '2030-01-01T00:00:00Z',
        'carsTier': 'D',
      });
      final service = SuperAdminFirestoreService(db);
      final before = await service.readTenantForLicensing('shop');
      Future<void> change() => service.changeSubscription(
        before,
        'pos',
        tier: 'B',
        limit: 2,
        delta: 0,
        excel: false,
        branches: false,
        grace: 2,
      );
      await change();
      final after = await service.readTenantForLicensing('shop');
      expect(after.posTier, 'B');
      expect(after.posDeviceLimit, 2);
      expect(after.posActivationCode, before.posActivationCode);
      expect(after.posExpiryDate, before.posExpiryDate);
      expect(after.carsTier, 'D');
      await expectLater(change(), throwsStateError);
      expect((await db.collection('activation_logs').get()).docs.length, 1);
    },
  );
  const endpoint = String.fromEnvironment('SUPABASE_URL');
  for (final status in [503, 504])
    test(
      'gateway $status failure on publish retries once with identical request',
      () async {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          Uri.parse(endpoint).port,
        );
        addTearDown(() => server.close(force: true));
        final bodies = <String>[];
        server.listen((r) async {
          bodies.add(await utf8.decoder.bind(r).join());
          r.response.statusCode = bodies.length == 1 ? status : 200;
          r.response.write(
            bodies.length == 1 ? 'gateway timeout' : '{"saved":true}',
          );
          await r.response.close();
        });
        await DeviceSeat.configure(
          token: 'fixture',
          tenant: 'shop',
          module: 'pos',
          tier: 'B',
          capacity: 2,
          active: true,
          code: 'fixture',
          expiry: DateTime.utc(2030),
        );
        expect(bodies.length, 2);
        expect(bodies.first, bodies.last);
      },
      skip: endpoint != 'http://127.0.0.1:38971',
    );
}
