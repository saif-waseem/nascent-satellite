import '../../../core/services/ledger_refresh.dart';
import '../../../core/services/previous_ledger.dart';
import 'package:gd_lan/gd_lan.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../core/services/firestore_rest_service.dart';
import '../../../core/services/local_db_service.dart';
import '../../../core/models/sync_queue_item.dart';

final customerRepositoryProvider = Provider((ref) => CustomerRepository(ref));

class CustomerRepository {
  final Ref _ref;
  FirestoreRestService get _restService => _ref.read(firestoreRestServiceProvider);

  CustomerRepository(this._ref);

  bool _onLan(String tenant) => LocalDbService.getBox<TenantModel>('tenants').get(tenant)?.usesPosLanMaster == true;
  Box<CustomerModel> get _customerBox => LocalDbService.getBox<CustomerModel>('customers');

  Future<List<CustomerModel>> getAllCustomersFuture(String tenantId) async {
    final cached = _customerBox.values.where((c) => c.tenantId == tenantId).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    
    if (LocalDbService.storesOnlyLocally(tenantId)) return cached;

    // Background fetch
    refreshCustomers(tenantId);
    PreviousLedger().readMissing(tenantId,'customers').catchError((Object e){debugPrint('Legacy ledger: $e');});
    
    return cached;
  }

  Future<void> refreshCustomers(String tenantId) async {
    if (LocalDbService.storesOnlyLocally(tenantId)) return;
    final guard=LedgerRefresh(tenantId,'customers',_customerBox);
    try {
      // Fetch from 'customers'
      final customerQuery = {
        'where': {
          'fieldFilter': {
            'field': {'fieldPath': 'tenantId'},
            'op': 'EQUAL',
            'value': {'stringValue': tenantId}
          }
        }
      };
      final posResults = await _restService.runQuery('customers', customerQuery);
      final posList = posResults.map((data) => CustomerModel.fromJson(data)).toList();

      // Fetch from 'users'
      final userQuery = {
        'where': {
          'fieldFilter': {
            'field': {'fieldPath': 'tenantId'},
            'op': 'EQUAL',
            'value': {'stringValue': tenantId}
          }
        }
      };
      final appResults = await _restService.runQuery('users', userQuery);
      final appList = appResults.where((data)=>data['tenantId']==tenantId).map((data) {
        final user = UserModel.fromJson(data);
        return CustomerModel(
          id: 'user_${user.id}',
          name: user.name ?? user.email.split('@').first,
          phoneNumber: user.phone ?? user.email,
          balance: user.balance,
          loyaltyPoints: user.loyaltyPoints,
          tenantId: tenantId,
          createdAt: user.createdAt,
        );
      }).toList();

      final combined = [...posList, ...appList];
      if (LocalDbService.storesOnlyLocally(tenantId)) return;
      guard.capturePending();
      final incoming={
        for (final c in combined)
          if(guard.accepts(c.id,c.tenantId,_customerBox.get(c.id)?.tenantId)) c.id:c,
      };
      if(incoming.isNotEmpty) await _customerBox.putAll(incoming);
    } catch (e) {
      debugPrint('Error fetching customers: $e');
    }
  }

  void _checkOwner(String tenant,String id,{String? incoming}) {
    final cached=_customerBox.get(id);
    if(tenant.trim().isEmpty || id.isEmpty || id.contains('/') ||
        (incoming!=null && incoming!=tenant) || (cached!=null && cached.tenantId!=tenant)){
      throw StateError('بيانات العميل لا تتطابق مع هذا المتجر');
    }
  }

  Future<void> addCustomer(String tenantId, CustomerModel customer) async {
    final id = customer.id.isEmpty ? DateTime.now().millisecondsSinceEpoch.toString() : customer.id;
    _checkOwner(tenantId,id,incoming:customer.tenantId);
    final finalCustomer = customer.copyWith(id: id, tenantId: tenantId, createdAt: DateTime.now());
    
    if(_onLan(tenantId))await (await LanSession.open(tenantId,'pos')).setBody('customers',id,finalCustomer.toJson());
    await _customerBox.put(id, finalCustomer);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    await LocalDbService.addToSyncQueue(
      collectionPath: 'customers/$id', 
      data: finalCustomer.toJson(), 
      action: customer.id.isNotEmpty ? SyncAction.update : SyncAction.create
    );
  }

  Future<void> updateCustomer(String tenantId, CustomerModel customer) async {
    _checkOwner(tenantId,customer.id,incoming:customer.tenantId);
    if(_onLan(tenantId))await (await LanSession.open(tenantId,'pos')).setBody('customers',customer.id,customer.toJson());
    await _customerBox.put(customer.id, customer);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    await LocalDbService.addToSyncQueue(
      collectionPath: 'customers/${customer.id}', 
      data: customer.toJson(), 
      action: SyncAction.update
    );
  }

  Future<void> updateCustomerPoints(String tenantId, String customerId, int newPoints) async {
    _checkOwner(tenantId,customerId);
    final customer = _customerBox.get(customerId);
    if (customer == null) return;

    final updated = customer.copyWith(loyaltyPoints: newPoints);
    if(_onLan(tenantId))await (await LanSession.open(tenantId,'pos')).setBody('customers',customerId,updated.toJson());
    await _customerBox.put(customerId, updated);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    final collection = customerId.startsWith('user_') ? 'users' : 'customers';
    final docId = customerId.startsWith('user_') ? customerId.replaceFirst('user_', '') : customerId;

    try {
      await _restService.setDocument('$collection/$docId', {'loyaltyPoints': newPoints}, isUpdate: true);
    } catch (e) {
      await LocalDbService.addToSyncQueue(
        collectionPath: '$collection/$docId', 
        data: {'loyaltyPoints': newPoints, 'id': docId, '_queueTenant':tenantId},
        action: SyncAction.update
      );
    }
  }

  Future<void> deleteCustomer(String tenantId, String customerId) async {
    _checkOwner(tenantId,customerId);
    if(!_customerBox.containsKey(customerId))return;
    if(_onLan(tenantId))await (await LanSession.open(tenantId,'pos')).setBody('customers',customerId,null);
    await _customerBox.delete(customerId);

    if (LocalDbService.storesOnlyLocally(tenantId)) return;

    await LocalDbService.addToSyncQueue(
      collectionPath: 'customers/$customerId', 
      data: {'tenantId':tenantId},
      action: SyncAction.delete
    );
  }
}

