import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  test('shop settings only write changed fields and preserve the subscription', () {
    final initial = TenantModel(id: 'shop', name: 'Old', createdAt: DateTime(2026), adminIds: []);
    final changed = initial.copyWith(name: 'New', posTier: 'D', posDeviceLimit: 10);
    expect(changed.settingsChangesSince(initial), {'name': 'New'});
    expect(initial.settingsChangesSince(initial), isEmpty);
  });
}
