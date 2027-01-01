import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/permissions_provider.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'switching store clears staff and ignores delayed selections from another store',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'seat_key_pos': 'fixture',
        for (final id in ['shop1', 'shop2'])
          'seat/pos/$id':
              '{"allowed":true,"tier":"D","expiry":"2099-01-01T00:00:00Z"}',
      });
      SharedPreferences.setMockInitialValues({'tenant_id': 'shop1'});
      final prefs = await SharedPreferences.getInstance();
      final scope = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(scope.dispose);
      StaffMemberModel staff(String tenant, {bool active = true}) =>
          StaffMemberModel(
            id: 'same',
            tenantId: tenant,
            name: 'staff',
            roleName: 'admin',
            isActive: active,
            createdAt: DateTime(2025),
          );
      void select(StaffMemberModel value) =>
          scope.read(currentStaffProvider.notifier).set(value);
      select(staff('shop1'));
      expect(scope.read(currentStaffProvider)?.tenantId, 'shop1');
      await scope.read(tenantIdProvider.notifier).setTenantId('shop2');
      expect(scope.read(currentStaffProvider), isNull);
      select(staff('shop1'));
      select(staff('shop2', active: false));
      expect(scope.read(currentStaffProvider), isNull);
      expect(scope.read(permissionsProvider), isEmpty);
      select(staff('shop2'));
      expect(scope.read(currentStaffProvider)?.tenantId, 'shop2');
      await scope.read(tenantIdProvider.notifier).clearTenantId();
      expect(scope.read(currentStaffProvider), isNull);
    },
  );
}
