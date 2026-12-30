import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import '../services/firestore_rest_service.dart';
import '../services/local_db_service.dart';

class TenantRepository {
  final FirestoreRestService _restService;

  TenantRepository(this._restService);

  Future<void> updateTenant(TenantModel previous, TenantModel tenant) async {
    final changes = tenant.settingsChangesSince(previous);
    if (changes.isEmpty) return;
    if (LocalDbService.storesOnlyLocally(tenant.id)) {
      await LocalDbService.getBox<TenantModel>('tenants').put(tenant.id, tenant);
      return;
    }
    await _restService.setDocument('tenants/${tenant.id}', changes, isUpdate: true);
  }
}

final tenantRepositoryProvider = Provider((ref) => TenantRepository(ref.watch(firestoreRestServiceProvider)));
