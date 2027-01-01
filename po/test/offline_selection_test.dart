import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/device_vault.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:hive_ce/hive.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/core/services/cashier_selection.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Offline extends FirestoreRestService {
  Offline() : super(projectId: 'test', apiKey: 'test');
  @override
  Future<Map<String, dynamic>?> getDocument(String path) async =>
      throw const SocketException('offline');
}

void main() {
  const selection = CashierSelection();
  const vault = DeviceVault();
  final today = DateTime.now().toUtc();
  final expiry = today.add(const Duration(days: 45));
  final shop = TenantModel(
    id: 'shop',
    name: 'local',
    adminIds: [],
    createdAt: today,
    isActive: true,
    isPosEnabled: true,
    posTier: 'D',
    posExpiryDate: expiry,
  );
  final seat = jsonEncode({
    'allowed': true,
    'tier': 'D',
    'expiry': expiry.toIso8601String(),
  });
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({
      'seat_key_pos': '1' * 64,
      'seat/pos/shop': seat,
    });
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'D survives cold starts and a missing preference for weeks offline, through expiry only',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      Hive.init(dir.path);
      Hive.registerAdapter(TenantModelAdapter());
      final box = await Hive.openBox<TenantModel>('tenants');
      await box.put('shop', shop);
      await box.close();
      await selection.select(await SharedPreferences.getInstance(), 'shop');
      for (final days in [1, 7, 30, 45, 46]) {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final tenants = await Hive.openBox<TenantModel>('tenants');
        await selection.restore(
          prefs,
          (id) => tenants.get(id),
          now: today.add(Duration(days: days)),
        );
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            firestoreRestServiceProvider.overrideWithValue(Offline()),
          ],
        );
        expect(container.read(tenantIdProvider), days < 45 ? 'shop' : '');
        final current = await container.read(tenantProvider.future);
        expect(current?.effectivePosTier, days < 45 ? 'D' : null);
        container.dispose();
        await tenants.close();
      }
    },
  );

  test(
    'upgrade remembers only the chosen store, switch clears the recovery pointer',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('tenant_id', 'shop');
      await selection.restore(prefs, (_) => shop);
      await prefs.remove('tenant_id');
      await selection.restore(prefs, (_) => shop);
      expect(prefs.getString('tenant_id'), 'shop');
      await selection.clear(prefs);
      await selection.restore(prefs, (_) => shop);
      expect(prefs.getString('tenant_id'), isNull);
    },
  );

  test(
    'no recovery with a revoked seat, another device, or a mismatched store',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await selection.select(prefs, 'shop');
      await prefs.remove('tenant_id');
      await selection.restore(prefs, (_) => shop.copyWith(isPosEnabled: false));
      expect(prefs.getString('tenant_id'), isNull);
      await selection.restore(prefs, (_) => shop.copyWith(id: 'other'));
      expect(prefs.getString('tenant_id'), isNull);
      await vault.write(key: 'seat_key_pos', value: '2' * 64);
      await selection.restore(prefs, (_) => shop);
      expect(prefs.getString('tenant_id'), isNull);
      await vault.write(key: 'seat_key_pos', value: '1' * 64);
      await vault.delete(key: 'seat/pos/shop');
      await selection.restore(prefs, (_) => shop);
      expect(prefs.getString('tenant_id'), isNull);
      await expectLater(selection.select(prefs, 'shop'), throwsFormatException);
    },
  );

  test(
    'simultaneous secure writes preserve the D license and staff snapshot',
    () async {
      await Future.wait([
        for (int n = 0; n < 80; n++) ...[
          vault.write(key: 'staff', value: '$n'),
          vault.write(key: 'seat/pos/shop', value: seat),
        ],
      ]);
      expect(await vault.read(key: 'staff'), '79');
      expect((await DeviceSeat.cached('shop', 'pos'))?['tier'], 'D');
    },
  );

  test('automatic license check cannot replace a missing device key', () async {
    await vault.delete(key: 'seat_key_pos');
    await expectLater(DeviceSeat.check('shop', 'pos'), throwsStateError);
    expect(await vault.read(key: 'seat_key_pos'), isNull);
  });
}
