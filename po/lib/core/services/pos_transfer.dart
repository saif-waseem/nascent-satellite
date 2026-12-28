import 'dart:convert';
import 'package:gd_lan/device_seat.dart';
import 'package:gd_lan/transfer.dart';
import 'package:gd_lan/gd_lan.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:http/http.dart' as http;
import '../models/sync_queue_item.dart';
import '../providers/tenant_provider.dart';
import 'local_db_service.dart';
import 'firebase_rest_auth_service.dart';
import 'firestore_rest_service.dart';
import 'previous_ledger.dart';
import '../../features/staff/data/attendance_repository.dart';

class PosTransfer extends TransferData {
  final WidgetRef ref;
  final String tenant;
  PosTransfer(this.ref, this.tenant);
  static const names = {
    'sales': 'sales_invoices',
    'purchases': 'purchase_invoices',
    'products': 'products',
    'categories': 'categories',
    'customers': 'customers',
    'suppliers': 'suppliers',
    'expenses': 'expenses',
    'staff': 'staff',
    'roles': 'roles',
    'attendance':'attendance',
  };
  @override
  Future<void> checkPending() async {
    if(ref.read(tenantProvider).asData?.value?.effectivePosTier=='A'){
      await ref.read(attendanceRepositoryProvider).recover(tenant,ref.read(sharedPreferencesProvider));
    }
    if (LocalDbService.getBox<SyncQueueItem>('sync_queue').values.any(
      (item) =>
          (item.data['tenantId'] ?? item.data['_queueTenant'] ?? tenant) ==
          tenant,
    ))
      throw StateError('أكمل مزامنة العمليات المعلّقة قبل النقل');
  }

  Future<Rows> local({Rows? insert}) async {
    final rows = <RecordMap>[];
    Future<void> collect<T>(String name, T Function(RecordMap) decode) async {
      final box = LocalDbService.getBox<T>(name);
      for (final row in insert ?? <RecordMap>[]) {
        if (row['collection'] != name) continue;
        final id = row['id'] as String;
        final key = const {'categories', 'staff', 'roles', 'attendance'}.contains(name) ? '$tenant/$id' : id;
        if (name=='attendance' && box.containsKey(key)) {
          final current = box.get(key) as AttendanceModel;
          if (!completesAttendance({'collection':name,'id':id,'body':current.toJson()},row)) {
            throw StateError('تغيّر سجل الدوام أثناء النقل. أعد المعاينة');
          }
        }
        if (!box.containsKey(key) || name=='attendance') {
          await box.put(key, decode(Map<String, dynamic>.from(row['body'])));
        }
      }
      if (insert != null) await box.flush();
      for (final key in box.keys) {
        final dynamic record = box.get(key);
        if (name == 'categories'
            ? !key.toString().startsWith('$tenant/')
            : record.tenantId != tenant)
          continue;
        rows.add({
          'collection': name,
          'id': record.id,
          'body': {
            ...Map<String, dynamic>.from(record.toJson()),
            'tenantId': tenant,
            'id': record.id,
          },
        });
      }
    }

    await collect<ProductModel>('products', ProductModel.fromJson);
    await collect<CategoryModel>('categories', CategoryModel.fromJson);
    await collect<SalesInvoiceModel>('sales', SalesInvoiceModel.fromJson);
    await collect<PurchaseInvoiceModel>(
      'purchases',
      PurchaseInvoiceModel.fromJson,
    );
    await collect<SupplierModel>('suppliers', SupplierModel.fromJson);
    await collect<CustomerModel>('customers', CustomerModel.fromJson);
    await collect<ExpenseModel>('expenses', ExpenseModel.fromJson);
    await collect<PosRoleModel>('roles', PosRoleModel.fromJson);
    await collect<StaffMemberModel>('staff', StaffMemberModel.fromJson);
    await collect<AttendanceModel>('attendance',(r)=>AttendanceRepository.decode(tenant,r));
    final debts = LocalDbService.getBox<String>('debt_history');
    for (final row in insert ?? <RecordMap>[]) {
      if (row['collection'] != 'debts') continue;
      final key = '$tenant/${row['id']}';
      if (!debts.containsKey(key))
        await debts.put(key, jsonEncode(row['body']));
    }
    if (insert != null) await debts.flush();
    for (final value in debts.values) {
      final body = jsonDecode(value);
      if (body['tenantId'] == tenant && body.containsKey('_pendingBalance'))
        throw StateError('راجع حركة الدين المعلّقة وأعد تشغيل التطبيق');
      if (body['tenantId'] == tenant)
        rows.add({'collection': 'debts', 'id': body['id'], 'body': body});
    }
    return rows;
  }

  @override
  Future<Rows> read(bool cloud) async {
    if (!cloud) return local();
    if (!await ref.read(authRestServiceProvider.notifier).ensureSession())
      throw StateError('يتطلب النقل اتصالاً بالخادم');
    final rest = ref.read(firestoreRestServiceProvider);
    final rows = <RecordMap>[];
    for (final e in names.entries) {
      final docs = const {'staff','roles','attendance'}.contains(e.key)
          ? await DeviceSeat.staffRows(tenant,e.key)
          : await rest.fetchTransferRows(e.value, tenant);
      for (final doc in docs) {
        if (doc['tenantId'] != tenant) throw StateError('سجل من متجر آخر');
        final dynamic record = switch (e.key) {
          'sales' => SalesInvoiceModel.fromJson(doc),
          'purchases' => PurchaseInvoiceModel.fromJson(doc),
          'products' => ProductModel.fromJson(doc),
          'categories' => CategoryModel.fromJson(doc),
          'suppliers' => SupplierModel.fromJson(doc),
          'customers' => CustomerModel.fromJson(doc),
          'expenses' => ExpenseModel.fromJson(doc),
          'staff' => StaffMemberModel.fromJson(doc),
          'roles' => PosRoleModel.fromJson(doc),
          'attendance' => AttendanceRepository.decode(tenant,doc),
          _ => throw StateError('سجل غير مدعوم'),
        };
        rows.add({
          'collection': e.key,
          'id': doc['id'],
          'body': {
            ...Map<String, dynamic>.from(record.toJson()),
            'tenantId': tenant,
            'id': doc['id'],
          },
        });
      }
    }
    final index = {for (final row in rows) (row['collection'], row['id']): row};
    void merge(String name, String id, RecordMap value) {
      index[(name, id)] = {
        'collection': name,
        'id': id,
        'body': {...value, 'id': id, 'tenantId': tenant},
      };
    }

    for (final p in await ProductCatalog.read(tenant)) {
      merge('products', p.id, p.toJson());
    }
    for (final c in await CategoryCatalog.read(tenant)) {
      merge('categories', c.id, c.toJson());
    }
    for (final table in ['sales_invoices', 'customers']) {
      await PreviousLedger().scan(tenant, table, (id, body) {
        final name = table == 'customers' ? 'customers' : 'sales';
        if (!index.containsKey((name, id))) merge(name, id, body);
      });
    }
    for (final account in index.values.toList()) {
      final name = account['collection'];
      if (name != 'customers' && name != 'suppliers') continue;
      final accountId = account['id'];
      for (final doc in await rest.fetchTransferRows(
        '$name/$accountId/transactions',
        tenant,
      )) {
        final id = doc['id'] as String;
        if (index.containsKey(('debts', id)))
          throw StateError('معرّف حركة متكرر: $id');
        merge('debts', id, {...doc, 'account': accountId, 'collection': name});
      }
    }
    return index.values.toList();
  }

  @override
  Future<void> save(Rows rows, bool cloud, {void Function(int,int)? report}) async {
    final target = await read(cloud);
    final incoming = {
      for (final row in rows) (row['collection'], row['id']): row,
    };
    if(incoming.length!=rows.length)throw StateError('راجع السجلات المتكررة قبل النقل');
    for (final row in target) {
      final key = (row['collection'], row['id']);
      if (completesAttendance(row,incoming[key])) continue;
      final other = incoming.remove(key);
      if (other == null || canonical(other) != canonical(row))
        throw StateError(
          'تعارض في ${row['collection']} · ${row['id']}. راجع السجل قبل النقل',
        );
    }
    final openStaff=<String>{};
    for (final r in rows) {
      if (r['collection']=='attendance') {
        final record=AttendanceRepository.decode(tenant,Map<String,dynamic>.from(r['body']));
        if(record.checkOut==null && !openStaff.add(record.staffId)) {
          throw StateError('يوجد حضور مفتوح متكرر للموظف نفسه');
        }
      }
      if ((r['collection'] != 'debts' && !names.containsKey(r['collection'])) ||
          r['body']['tenantId'] != tenant ||
          r['id'] != r['body']['id'])
        throw StateError('راجع السجلات غير المتوافقة قبل النقل');
    }
    // Apply closures before new open punches for the same employee.
    bool open(RecordMap r) => r['collection']=='attendance' && r['body']['checkOut']==null;
    final ordered = [
      ...rows.where((r)=>!open(r)),
      ...rows.where(open),
    ];
    final matched=rows.length-incoming.length;
    var written=0;
    report?.call(0,matched);
    if (!cloud) {
      await local(insert: ordered.where((r)=>incoming.containsKey((r['collection'],r['id']))).toList());
      report?.call(incoming.length,matched);
      return;
    }
    final sqlIds = {
      for (final p in await ProductCatalog.read(tenant)) ('products', p.id),
      for (final c in await CategoryCatalog.read(tenant)) ('categories', c.id),
    };
    for (final row in ordered) {
      final name = row['collection'];
      final body = Map<String, dynamic>.from(row['body']);
      final id = row['id'];
      if (incoming.containsKey((name, id))) {
        String path = '${names[name]}/$id';
        if (name == 'debts') {
          if (!['customers', 'suppliers'].contains(body['collection']) ||
              !rows.any(
                (a) =>
                    a['collection'] == body['collection'] &&
                    a['id'] == body['account'],
              ))
            throw StateError('حركة بلا حساب');
          path = "${body['collection']}/${body['account']}/transactions/$id";
        }
        if (name == 'staff' || name == 'roles' || name == 'attendance') {
          final result = await DeviceSeat.staff(tenant, {
            'op':'import','table':name,'id':id,'row':body,
          });
          if (result['saved'] != true) throw StateError('تعذر تأكيد نقل الموظفين');
        } else {
          await ref.read(firestoreRestServiceProvider).setDocument(path, body);
        }
      }
      if ((name == 'products' || name == 'categories') &&
          !sqlIds.contains((name, id))) {
        final payload = name == 'products'
            ? ProductCatalog.encode(ProductModel.fromJson(body))
            : {
                'id': id,
                'tenant_id': tenant,
                'name': body['name'],
                'icon': body['icon'],
              };
        final res = await http
            .post(
              Uri.parse('${ProductCatalog.url}/rest/v1/$name'),
              headers: {
                'apikey': ProductCatalog.key,
                'content-type': 'application/json',
              },
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 20));
        if (res.statusCode != 201)
          throw StateError('تعذّر نسخ $name إلى Supabase');
      }
      if(incoming.containsKey((name,id)))report?.call(++written,matched);
    }
  }
}
