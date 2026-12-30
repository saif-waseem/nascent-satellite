import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
export 'package:hive_ce/hive.dart';
import 'package:shared_models/shared_models.dart';
import 'package:path_provider/path_provider.dart';
import '../models/sync_queue_item.dart';

class LocalDbService {
  static Future<void> init() async {
    final appDocDir = await getApplicationDocumentsDirectory();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      final support = await getApplicationSupportDirectory();
      final destination = Directory('${support.path}/cashier_database');
      await prepareWindowsDatabase(appDocDir, destination);
      Hive.init(destination.path);
    } else {
      await Hive.initFlutter(appDocDir.path);
    }

    // Register All Adapters from shared_models
    Hive.registerAdapter(ProductModelAdapter());
    Hive.registerAdapter(ProductVariantAdapter());
    Hive.registerAdapter(ProductStorageLocationAdapter());
    Hive.registerAdapter(CategoryModelAdapter());
    Hive.registerAdapter(TenantModelAdapter());
    Hive.registerAdapter(UserModelAdapter());

    Hive.registerAdapter(SalesInvoiceModelAdapter());
    Hive.registerAdapter(SalesItemAdapter());
    Hive.registerAdapter(SalesInvoiceStatusAdapter());
    Hive.registerAdapter(PurchaseInvoiceModelAdapter());
    Hive.registerAdapter(InvoiceItemAdapter());
    Hive.registerAdapter(PurchaseInvoiceStatusAdapter());

    Hive.registerAdapter(CustomerModelAdapter());
    Hive.registerAdapter(ExpenseModelAdapter());
    Hive.registerAdapter(SupplierModelAdapter());
    Hive.registerAdapter(StaffMemberModelAdapter());
    Hive.registerAdapter(PosRoleModelAdapter());
    Hive.registerAdapter(AttendanceModelAdapter());

    // Sync Queue
    Hive.registerAdapter(SyncActionAdapter());
    Hive.registerAdapter(SyncQueueItemAdapter());
    
    // Open Common Boxes
    await Hive.openBox<String>('debt_history');
    await Hive.openBox<ProductModel>('products');
    await Hive.openBox<CategoryModel>('categories');
    await Hive.openBox<SalesInvoiceModel>('sales');
    await Hive.openBox<PurchaseInvoiceModel>('purchases');
    await Hive.openBox<SupplierModel>('suppliers');
    await Hive.openBox<CustomerModel>('customers');
    await Hive.openBox<ExpenseModel>('expenses');
    await Hive.openBox<StaffMemberModel>('staff');
    await Hive.openBox<PosRoleModel>('roles');
    await Hive.openBox<AttendanceModel>('attendance');
    await Hive.openBox<TenantModel>('tenants');
    await Hive.openBox<SyncQueueItem>('sync_queue');
    final history=getBox<String>('debt_history');
    for(final key in history.keys.toList()){
      final row=jsonDecode(history.get(key)!) as Map<String,dynamic>;
      final next=row.remove('_pendingBalance');
      if(next==null)continue;
      final dynamic box=row['collection']=='customers'?getBox<CustomerModel>('customers'):getBox<SupplierModel>('suppliers');
      final dynamic account=box.get(row['account']);
      if(account==null||account.tenantId!=row['tenantId'])continue;
      await box.put(account.id,account.copyWith(balance:(next as num).toDouble()));
      await history.put(key,jsonEncode(row));
    }

  }

  /// Publish the complete copy in one rename so an interrupted migration can retry.
  static Future<void> prepareWindowsDatabase(Directory legacy, Directory target) async {
    if (await target.exists()) return;
    await target.parent.create(recursive: true);
    final staging = await target.parent.createTemp('cashier-migration-');
    try {
      const boxes = ['products', 'categories', 'sales', 'purchases', 'suppliers',
        'customers', 'expenses', 'staff', 'roles', 'attendance', 'tenants', 'sync_queue'];
      final files = await legacy.list().where((file) =>
          boxes.any((box) => file.uri.pathSegments.last == '$box.hive')).toList();
      for (final file in files) {
        final copy = File('${staging.path}/${file.uri.pathSegments.last}');
        final input = await File(file.path).open();
        try {
          final output = await copy.open(mode: FileMode.write);
          try {
            while (true) {
              final chunk = await input.read(64 * 1024);
              if (chunk.isEmpty) break;
              await output.writeFrom(chunk);
            }
          } finally {
            await output.close();
          }
        } finally {
          await input.close();
        }
      }
      await staging.rename(target.path);
    } on FileSystemException catch (error) {
      if (await target.exists()) return;
      if (error.osError?.errorCode == 362) {
        throw StateError('شغّل OneDrive لإتاحة ملفات الكاشير القديمة، ثم أعد فتح الكاشير. بقيت الفواتير وسجل المزامنة في مكانهما.');
      }
      rethrow;
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  /// An activated local subscription keeps business records under its real shop ID.
  static bool storesOnlyLocally(String tenantId) {
    if (tenantId == 'local_default' || tenantId.isEmpty) return true;
    final tenant = getBox<TenantModel>('tenants').get(tenantId);
    return tenant == null || !tenant.isPosCloudAllowed;
  }

  // Helper methods to interact with boxes
  static Box<T> getBox<T>(String name) => Hive.box<T>(name);

  static Future<void> addToSyncQueue({
    required String collectionPath,
    required Map<String, dynamic> data,
    required SyncAction action,
  }) async {
    final box = getBox<SyncQueueItem>('sync_queue');
    final id = data['id'] ?? DateTime.now().millisecondsSinceEpoch.toString();
    
    if(data['tenantId']==null && data['_queueTenant']==null){
      final id=(await SharedPreferences.getInstance()).getString('tenant_id');
      if(id!=null && id.isNotEmpty)data={...data,'_queueTenant':id};
    }
    await box.add(SyncQueueItem(
      id: id,
      collectionPath: collectionPath,
      data: data,
      action: action,
      createdAt: DateTime.now(),
    ));
  }
}
