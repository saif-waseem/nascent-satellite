import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/widgets/cashier_lan_cache.dart';

void main() {
  test(
    'LAN changes cannot delete or overwrite another shop with the same record id',
    () {
      expect(acceptCashierChange('one', 'two', null), isFalse);
      expect(acceptCashierChange('one', 'one', null), isTrue);
      expect(
        () => acceptCashierChange('one', 'two', {'tenantId': 'one'}),
        throwsStateError,
      );
      expect(
        () => acceptCashierChange('one', null, {'tenantId': 'two'}),
        throwsStateError,
      );
      expect(acceptCashierChange('one', 'one', {'tenantId': 'one'}), isTrue);
      expect(acceptCashierChange('one', null, {'id': 'category'}), isTrue);
    },
  );
}
