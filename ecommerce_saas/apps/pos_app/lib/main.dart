import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:pos_app/main.dart' as cashier;
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'firebase_options.dart';

void main() => cashier.startCashier(
  firebaseOptions: DefaultFirebaseOptions.currentPlatform,
  migrate: importPreviousInstallation,
);

dynamic normalize(dynamic value) {
  if(value is Timestamp) return value.toDate().toUtc().toIso8601String();
  if(value is Map) return <String,dynamic>{for(final e in value.entries) e.key.toString():normalize(e.value)};
  if(value is List) return value.map(normalize).toList();
  return value;
}

Future<void> importPreviousInstallation(SharedPreferences prefs) async {
  final tenant = prefs.getString('tenant_id');
  if(tenant==null || tenant.isEmpty || tenant=='demo' || tenant=='local_store')return;
  final marker='legacy_pos_import_v1/$tenant';
  if(prefs.getBool(marker)==true)return;
  final saved=prefs.getString('pos_license/$tenant');
  if(saved!=null){
    final shop=TenantModel.fromJson(jsonDecode(saved));
    final tenants=LocalDbService.getBox<TenantModel>('tenants');
    if(shop.id==tenant && !tenants.containsKey(tenant))await tenants.put(tenant,shop);
  }
  final db=FirebaseFirestore.instance;
  db.settings=const Settings(persistenceEnabled:true,cacheSizeBytes:Settings.CACHE_SIZE_UNLIMITED);
  await db.disableNetwork();
  await copyCache(db,tenant);
  await prefs.setBool(marker,true);
}

Future<void> copyCache(FirebaseFirestore db,String tenant) async {
  Future<void> copy<T>(String collection,String target,T Function(Map<String,dynamic>) decode) async {
    final docs=await db.collection(collection).where('tenantId',isEqualTo:tenant).get(const GetOptions(source:Source.cache));
    final box=LocalDbService.getBox<T>(target);
    for(final doc in docs.docs){
      final key=target=='categories'?'$tenant/${doc.id}':doc.id;
      if(box.containsKey(key)){
        final old=box.get(key);
        if(target!='categories' && (old as dynamic).tenantId!=tenant){
          throw StateError('تعارض مع سجل متجر آخر في $collection. احتفظ بنسختك السابقة.');
        }
        continue;
      }
      final data=Map<String,dynamic>.from(normalize(doc.data()));
      if(data['tenantId']!=tenant)continue;
      data['id']=doc.id;
      await box.put(key,decode(data));
    }
    await box.flush();
  }
  // Copy records directly: replaying invoices would deduct stock a second time.
  await copy<ProductModel>('products','products',ProductModel.fromJson);
  await copy<CategoryModel>('categories','categories',CategoryModel.fromJson);
  await copy<SalesInvoiceModel>('sales_invoices','sales',SalesInvoiceModel.fromJson);
  await copy<PurchaseInvoiceModel>('purchase_invoices','purchases',PurchaseInvoiceModel.fromJson);
  await copy<CustomerModel>('customers','customers',CustomerModel.fromJson);
  await copy<SupplierModel>('suppliers','suppliers',SupplierModel.fromJson);
  await copy<ExpenseModel>('expenses','expenses',ExpenseModel.fromJson);
  await copy<StaffMemberModel>('staff','staff',StaffMemberModel.fromJson);
}
