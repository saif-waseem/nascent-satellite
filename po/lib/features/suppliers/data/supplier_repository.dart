import 'package:gd_lan/local_books.dart';
import '../../../core/providers/tenant_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../core/services/firestore_rest_service.dart';
import '../../../core/services/local_db_service.dart';
import '../../../core/models/sync_queue_item.dart';

final supplierRepositoryProvider = Provider((ref) => SupplierRepository(ref));

class SupplierRepository {
  final Ref _ref;
  FirestoreRestService get _restService => _ref.read(firestoreRestServiceProvider);

  SupplierRepository(this._ref);
  String? get localTenant => _ref.read(tenantProvider).value?.usesPosLanMaster == true?_ref.read(tenantIdProvider):null;

  Box<SupplierModel> get _supplierBox => LocalDbService.getBox<SupplierModel>('suppliers');

  Future<List<SupplierModel>> getSuppliers(String tenantId) async {
    if(tenantId==localTenant){return LocalBooks(tenantId).list('suppliers',SupplierModel.fromJson);}
    final cached = _supplierBox.values.where((s) => s.tenantId == tenantId).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    
    if (LocalDbService.storesOnlyLocally(tenantId)) return cached;

    // Background fetch
    _fetchSuppliersRemote(tenantId);
    
    return cached;
  }

  Future<void> _fetchSuppliersRemote(String tenantId) async {
    try {
      final query = {
        'where': {
          'fieldFilter': {
            'field': {'fieldPath': 'tenantId'},
            'op': 'EQUAL',
            'value': {'stringValue': tenantId}
          }
        }
      };
      final results = await _restService.runQuery('suppliers', query);
      final list = results.map((data) => SupplierModel.fromJson(data)).toList();
      for (var s in list) {
        await _supplierBox.put(s.id, s);
      }
    } catch (e) {
      debugPrint('Error fetching suppliers: $e');
    }
  }

  Future<void> addSupplier(String tenantId, SupplierModel supplier) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).save('suppliers',supplier.id,supplier.toJson());return;}
    final id = supplier.id.isEmpty ? DateTime.now().millisecondsSinceEpoch.toString() : supplier.id;
    final finalSupplier = supplier.copyWith(id: id, tenantId: tenantId);
    
    await _supplierBox.put(id, finalSupplier);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    await LocalDbService.addToSyncQueue(
      collectionPath: 'suppliers/$id', 
      data: finalSupplier.toJson(), 
      action: supplier.id.isNotEmpty ? SyncAction.update : SyncAction.create
    );
  }

  Future<void> updateSupplier(String tenantId, SupplierModel supplier) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).save('suppliers',supplier.id,supplier.toJson());return;}
    await _supplierBox.put(supplier.id, supplier);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    await LocalDbService.addToSyncQueue(
      collectionPath: 'suppliers/${supplier.id}', 
      data: supplier.toJson(), 
      action: SyncAction.update
    );
  }

  Future<void> deleteSupplier(String tenantId, String supplierId) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).remove('suppliers',supplierId);return;}
    await _supplierBox.delete(supplierId);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    await LocalDbService.addToSyncQueue(
      collectionPath: 'suppliers/$supplierId', 
      data: {}, 
      action: SyncAction.delete
    );
  }

  Future<SupplierModel?> getSupplier(String tenantId, String supplierId) async {
    if(tenantId==localTenant){return LocalBooks(tenantId).get('suppliers',supplierId,SupplierModel.fromJson);}
    final cached = _supplierBox.get(supplierId);
    if (cached != null) return cached;

    if (LocalDbService.storesOnlyLocally(tenantId)) return null;

    try {
      final data = await _restService.getDocument('suppliers/$supplierId');
      if (data == null) return null;
      final supplier = SupplierModel.fromJson(data);
      await _supplierBox.put(supplier.id, supplier);
      return supplier;
    } catch (e) {
      return null;
    }
  }
}
