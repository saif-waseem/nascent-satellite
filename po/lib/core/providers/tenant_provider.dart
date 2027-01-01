import '../services/cashier_selection.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_models/shared_models.dart';
import '../services/firestore_rest_service.dart';
import '../services/local_db_service.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('Initialize sharedPreferencesProvider in main.dart');
});

class TenantIdNotifier extends Notifier<String> {
  @override
  String build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final id = prefs.getString('tenant_id') ?? '';
    return CashierSelection.valid(id) ? id : '';
  }

  Future<void> setTenantId(String id) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await const CashierSelection().select(prefs, id);
    state = id;
  }
  
  Future<void> clearTenantId() async {
    final prefs = ref.read(sharedPreferencesProvider);
    await const CashierSelection().clear(prefs);
    state = '';
  }
}

final tenantIdProvider = NotifierProvider<TenantIdNotifier, String>(TenantIdNotifier.new);

final tenantProvider = FutureProvider<TenantModel?>((ref) async {
  final tenantId = ref.watch(tenantIdProvider);
  if (tenantId.isEmpty || tenantId == 'local_default') return null;

  final restService = ref.watch(firestoreRestServiceProvider);
  // Local first
  final box = LocalDbService.getBox<TenantModel>('tenants');
  final saved = box.get(tenantId);
  final localTenant = saved?.withDevicePlan('pos',await DeviceSeat.cached(tenantId,'pos'));
  if(localTenant!=null && saved!=localTenant) await box.put(tenantId,localTenant);
  if(!ref.mounted)return null;
  
  if (localTenant != null) {
    // Background update
    _updateTenantFromNetwork(ref, tenantId, box);
    return localTenant;
  }

  // If not local, must fetch from network
  try {
    final data = await restService.getDocument('tenants/$tenantId');
    if (data == null) return null;
    final raw = TenantModel.fromJson(data);
    if(raw.id!=tenantId)throw StateError('Tenant mismatch');
    final t = raw.withDevicePlan('pos',await DeviceSeat.cached(tenantId,'pos'));
    await box.put(t.id, t);
    return t;
  } catch (e) {
    debugPrint('Error fetching TenantModel: $e');
    return null;
  }
});

Future<void> _updateTenantFromNetwork(Ref ref, String tenantId, Box<TenantModel> box) async {
  try {
    final local = box.get(tenantId);
    final restService = ref.read(firestoreRestServiceProvider);
    final data = await restService.getDocument('tenants/$tenantId');
    if (data != null) {
      final raw = TenantModel.fromJson(data);
    if(raw.id!=tenantId)throw StateError('Tenant mismatch');
    final t = raw.withDevicePlan('pos',await DeviceSeat.cached(tenantId,'pos'));
      if (!ref.mounted) return;
      await box.put(t.id, t);
      if (local != t && ref.mounted) {
        ref.invalidate(tenantProvider);
      }
    }
  } catch (e) {
    // Ignore offline errors
  }
}
