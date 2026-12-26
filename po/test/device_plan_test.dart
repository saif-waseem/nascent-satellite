import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  final shop = TenantModel(
    id: 'test',
    name: 'test',
    adminIds: [],
    createdAt: DateTime(2025),
    isActive: true,
    isPosEnabled: true,
    isCarsEnabled: true,
    posTier: 'A',
    carsTier: 'A',
  );
  final seat = {
    'allowed': true,
    'tier': 'B',
    'expiry': '2030-12-19T00:00:00Z',
    'capacity': 2,
  };
  test(
    'A to B applies only to the approved module and survives stale metadata',
    () {
      final pos = shop.withDevicePlan('pos', seat);
      expect(pos.usesPosLanMaster, isTrue);
      expect(pos.posDeviceLimit, 2);
      expect(pos.posExpiryDate!.year, 2030);
      expect(pos.effectiveCarsTier, 'A');
      expect(pos.copyWith(posTier: 'A').withDevicePlan('pos', seat), pos);
      final cars = shop.withDevicePlan('cars', seat);
      expect(cars.usesCarsLanMaster, isTrue);
      expect(cars.effectivePosTier, 'A');
    },
  );
  test('pending, denied and invalid decisions cannot switch tiers', () {
    for (final change in [
      {'allowed': false},
      {
        'transfer': {'pending': true},
      },
      {'tier': 'unknown'},
      {'expiry': 'bad'},
    ]) {
      expect(shop.withDevicePlan('pos', {...seat, ...change}), same(shop));
    }
    final disabled = shop.copyWith(isPosEnabled: false);
    expect(disabled.withDevicePlan('pos', seat), same(disabled));
  });
}
