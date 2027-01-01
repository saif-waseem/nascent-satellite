import 'package:gd_lan/device_seat.dart';
import 'package:gd_lan/device_vault.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A pointer to the explicitly selected shop, never a second license.
/// A missing selection must not pick an arbitrary shop from the tenant box.
class CashierSelection {
  const CashierSelection();
  static const _vault = DeviceVault();
  static const _key = 'cashier_active_tenant_v1';
  static const preference = 'tenant_id';

  static bool valid(String id) =>
      id.trim().isNotEmpty &&
      !const ['local_default', 'demo', 'local_store'].contains(id);

  Future<void> select(SharedPreferences prefs, String id) async {
    if (!valid(id)) throw const FormatException('معرّف المتجر غير صالح.');
    final device = await DeviceSeat.transferLabel(id, 'pos');
    if (device == null || await DeviceSeat.cached(id, 'pos') == null) {
      throw const FormatException('تعذّر تأكيد حفظ اعتماد هذا الجهاز.');
    }
    // Never restore the previous shop after a failed switch.
    await _vault.delete(key: _key);
    if (!await prefs.setString(preference, id)) {
      throw const FormatException(
        'تعذّر حفظ المتجر. تحقق من مساحة التخزين وصلاحيات التطبيق.',
      );
    }
    await _vault.write(key: _key, value: '$device:$id');
  }

  Future<void> clear(SharedPreferences prefs) async {
    await _vault.delete(key: _key);
    if (!await prefs.remove(preference)) {
      throw const FormatException('تعذّر حفظ تغيير المتجر على هذا الجهاز.');
    }
  }

  Future<void> restore(
    SharedPreferences prefs,
    TenantModel? Function(String) lookup, {
    DateTime? now,
  }) async {
    final stored = prefs.getString(preference);
    if (stored != null && !valid(stored)) return;
    final pointer = await _vault.read(key: _key);
    final split = pointer?.indexOf(':') ?? -1;
    final id = stored ?? (split == 8 ? pointer!.substring(split + 1) : '');
    if (!valid(id)) return;
    final shop = lookup(id);
    if (shop == null || shop.id != id || !shop.isActive || !shop.isPosEnabled)
      return;
    final device = await DeviceSeat.transferLabel(id, 'pos');
    if (device == null) return;
    final expected = '$device:$id';
    if (stored == null && pointer != expected) return;
    final seat = await DeviceSeat.cached(id, 'pos');
    if (seat == null || seat['transfer'] != null) return;
    final expiry = shop.withDevicePlan('pos', seat).posExpiryDate;
    if (expiry != null && !expiry.isAfter(now ?? DateTime.now())) return;
    if (stored == null) {
      if (!await prefs.setString(preference, id)) {
        throw const FormatException('تعذّر استعادة اختيار المتجر.');
      }
    } else if (pointer != expected) {
      // Backfill installations activated before this change.
      await _vault.write(key: _key, value: expected);
    }
  }
}
