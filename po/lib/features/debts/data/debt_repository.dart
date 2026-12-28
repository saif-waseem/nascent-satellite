import 'package:gd_lan/local_books.dart';
import '../../../core/providers/tenant_provider.dart';
import 'dart:async';
import 'dart:convert';
import '../../../core/services/local_db_service.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../core/services/firestore_rest_service.dart';

class DebtRepository {
  final FirestoreRestService _restService;

  final String? localTenant;
  final String? offline;
  DebtRepository(this._restService,[this.localTenant,this.offline]);
  static final busy=<String>{};
  Future<void> _record(String name,String account,double amount,String type,String? note)async{
    if(!amount.isFinite||amount<=0)throw StateError('المبلغ غير صالح');
    final key='$offline/$name/$account';
    if(!busy.add(key))throw StateError('انتظر اكتمال الحركة السابقة');
    try{
      final dynamic box=name=='customers'?LocalDbService.getBox<CustomerModel>(name):LocalDbService.getBox<SupplierModel>(name);
      final dynamic old=box.get(account);
      if(old==null||old.tenantId!=offline)throw StateError('الحساب غير موجود على الجهاز');
      final history=LocalDbService.getBox<String>('debt_history');
      final id=DateTime.now().microsecondsSinceEpoch.toString();
      final next=old.balance+(type=='payment'?-amount:amount);
      final body={'tenantId':offline,'id':id,'account':account,'collection':name,'amount':amount,'type':type,'note':note,'date':DateTime.now().toUtc().toIso8601String()};
      await history.put('$offline/$id',jsonEncode({...body,'_pendingBalance':next}));
      await box.put(account,old.copyWith(balance:next));
      await history.put('$offline/$id',jsonEncode(body));
    }finally{busy.remove(key);}
  }
  List<Map<String,dynamic>> _history(String name,String account)=>LocalDbService.getBox<String>('debt_history').values
    .map((s)=>jsonDecode(s) as Map<String,dynamic>).where((r)=>r['tenantId']==offline&&r['collection']==name&&r['account']==account).toList()
    ..sort((a,b)=>b['date'].compareTo(a['date']));

  // --- Customer Debts ---
  
  Future<List<CustomerModel>> getCustomersWithDebts(String tenantId) async {
    if(tenantId==localTenant){return (await LocalBooks(tenantId).list('customers',CustomerModel.fromJson)).where((v)=>v.balance!=0).toList();}
    if(tenantId==offline)return LocalDbService.getBox<CustomerModel>('customers').values.where((v)=>v.tenantId==tenantId&&v.balance!=0).toList();
    // Fetch POS-only customers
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
        
    // Fetch Store-registered users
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
    final storeList = appResults.map((data) {
      final user = UserModel.fromJson(data);
      return CustomerModel(
        id: 'user_${user.id}',
        tenantId: tenantId,
        name: user.name ?? user.email.split('@').first,
        phoneNumber: user.phone ?? user.email,
        balance: user.balance,
        createdAt: user.createdAt,
        loyaltyPoints: user.loyaltyPoints,
      );
    }).toList();

    final combined = [...posList, ...storeList];
    combined.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return combined;
  }

  Future<void> recordCustomerPayment(String tenantId, String customerId, double amount, {String? note, String? customerName}) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).record('customers',customerId,amount,'payment',note);return;}
    if(tenantId==offline)return _record('customers',customerId,amount,'payment',note);
    final isStoreUser = customerId.startsWith('user_');
    final collection = isStoreUser ? 'users' : 'customers';
    final docId = isStoreUser ? customerId.replaceFirst('user_', '') : customerId;
    
    final data = await _restService.getDocument('$collection/$docId');
    
    if (data == null) {
      if (isStoreUser) throw Exception('Store user not found');
      // Create new POS customer
      final newCustomer = CustomerModel(
        id: customerId,
        name: customerName ?? 'User $customerId',
        phoneNumber: '',
        balance: -amount,
        tenantId: tenantId,
        createdAt: DateTime.now(),
      );
      await _restService.setDocument('customers/$customerId', newCustomer.toJson());
    } else {
      final currentBalance = (data['balance'] as num? ?? 0.0).toDouble();
      await _restService.setDocument('$collection/$docId', {
        'balance': currentBalance - amount,
        'tenantId': tenantId,
      }, isUpdate: true);
    }
    
    // Add transaction to subcollection
    final transId = DateTime.now().millisecondsSinceEpoch.toString();
    await _restService.setDocument('$collection/$docId/transactions/$transId', {
      'amount': amount,
      'type': 'payment',
      'date': DateTime.now().toIso8601String(),
      'note': note ?? 'تسديد وصل',
      'tenantId': tenantId,
    });
  }

  Future<void> recordCustomerDebt(String tenantId, String customerId, double amount, {String? note, String? customerName}) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).record('customers',customerId,amount,'debt',note);return;}
    if(tenantId==offline)return _record('customers',customerId,amount,'debt',note);
    final isStoreUser = customerId.startsWith('user_');
    final collection = isStoreUser ? 'users' : 'customers';
    final docId = isStoreUser ? customerId.replaceFirst('user_', '') : customerId;
    
    final data = await _restService.getDocument('$collection/$docId');
    
    if (data == null) {
      if (isStoreUser) throw Exception('Store user not found');
      final newCustomer = CustomerModel(
        id: customerId,
        name: customerName ?? 'User $customerId',
        phoneNumber: '',
        balance: amount,
        tenantId: tenantId,
        createdAt: DateTime.now(),
      );
      await _restService.setDocument('customers/$customerId', newCustomer.toJson());
    } else {
      final currentBalance = (data['balance'] as num? ?? 0.0).toDouble();
      await _restService.setDocument('$collection/$docId', {
        'balance': currentBalance + amount,
        'tenantId': tenantId,
      }, isUpdate: true);
    }
    
    final transId = DateTime.now().millisecondsSinceEpoch.toString();
    await _restService.setDocument('$collection/$docId/transactions/$transId', {
      'amount': amount,
      'type': 'debt',
      'date': DateTime.now().toIso8601String(),
      'note': note ?? 'إضافة دين يدوي',
      'tenantId': tenantId,
    });
  }

  // --- Supplier Debts ---

  Future<List<SupplierModel>> getSuppliers(String tenantId) async {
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
    final list = results.map((d) => SupplierModel.fromJson(d)).toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  Future<void> recordSupplierPayment(String tenantId, String supplierId, double amount, {String? note}) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).record('suppliers',supplierId,amount,'payment',note);return;}
    if(tenantId==offline)return _record('suppliers',supplierId,amount,'payment',note);
    final data = await _restService.getDocument('suppliers/$supplierId');
    if (data == null) return;
    
    final currentBalance = (data['balance'] as num? ?? 0.0).toDouble();
    await _restService.setDocument('suppliers/$supplierId', {
      'balance': currentBalance - amount,
    }, isUpdate: true);
    
    final transId = DateTime.now().millisecondsSinceEpoch.toString();
    await _restService.setDocument('suppliers/$supplierId/transactions/$transId', {
      'amount': amount,
      'type': 'payment',
      'date': DateTime.now().toIso8601String(),
      'note': note ?? 'تسديد دفع للمورد',
      'tenantId': tenantId,
    });
  }

  Future<void> recordSupplierDebt(String tenantId, String supplierId, double amount, {String? note}) async {
    if(tenantId==localTenant){await LocalBooks(tenantId).record('suppliers',supplierId,amount,'debt',note);return;}
    if(tenantId==offline)return _record('suppliers',supplierId,amount,'debt',note);
    final data = await _restService.getDocument('suppliers/$supplierId');
    if (data == null) return;
    
    final currentBalance = (data['balance'] as num? ?? 0.0).toDouble();
    await _restService.setDocument('suppliers/$supplierId', {
      'balance': currentBalance + amount,
    }, isUpdate: true);
    
    final transId = DateTime.now().millisecondsSinceEpoch.toString();
    await _restService.setDocument('suppliers/$supplierId/transactions/$transId', {
      'amount': amount,
      'type': 'debt',
      'date': DateTime.now().toIso8601String(),
      'note': note ?? 'إضافة دين يدوي (للمورد)',
      'tenantId': tenantId,
    });
  }

  Future<List<Map<String, dynamic>>> getCustomerTransactions(String customerId, {required String tenantId}) async {
    if(offline!=null)return _history('customers',customerId);
    if(localTenant!=null){return LocalBooks(localTenant!).transactions('customers',customerId).first;}
    final isStoreUser = customerId.startsWith('user_');
    final collection = isStoreUser ? 'users' : 'customers';
    final docId = isStoreUser ? customerId.replaceFirst('user_', '') : customerId;
    
    return await _restService.fetchTransferRows('$collection/$docId/transactions',tenantId);
  }

  Future<List<Map<String, dynamic>>> getSupplierTransactions(String supplierId, {required String tenantId}) async {
    if(offline!=null)return _history('suppliers',supplierId);
    if(localTenant!=null){return LocalBooks(localTenant!).transactions('suppliers',supplierId).first;}
    return await _restService.fetchTransferRows('suppliers/$supplierId/transactions',tenantId);
  }
}

final debtRepositoryProvider = Provider((ref) => DebtRepository(ref.watch(firestoreRestServiceProvider),ref.watch(tenantProvider).value?.usesPosLanMaster == true?ref.watch(tenantIdProvider):null,
  ref.watch(tenantProvider).value?.effectivePosTier=='A'?ref.watch(tenantIdProvider):null));
