import 'ledger_refresh.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:shared_models/shared_models.dart';
import 'local_db_service.dart';

// Recover SQL-only history without replaying the sale or changing stock.
class PreviousLedger {
  static final _requests = <(String, String), Future<void>>{};
  Future<void> readMissing(String tenant, String table) {
    final key = (tenant, table);
    return _requests.putIfAbsent(key, () async {
      try {
        await _read(tenant, table);
      } catch (_) {
        _requests.remove(key);
        rethrow;
      }
    });
  }

  Future<void> scan(
    String tenant,
    String table,
    void Function(String, Map<String, dynamic>) receive,
  ) => _read(tenant, table, receive);
  Future<void> _read(
    String tenant,
    String table, [
    void Function(String, Map<String, dynamic>)? receive,
  ]) async {
    if (receive == null && LocalDbService.storesOnlyLocally(tenant)) return;
    final sales = table == 'sales_invoices';
    if (!sales && table != 'customers') throw ArgumentError.value(table);
    final pending = receive==null && !sales
        ? LedgerRefresh(tenant,table,LocalDbService.getBox<CustomerModel>('customers'))
        : null;
    String? after;
    while(true) {
      if(receive==null && LocalDbService.storesOnlyLocally(tenant))return;
      final result=await DeviceSeat.archive(tenant,table,after:after);
      pending?.capturePending();
      final rows=result['rows'] as List;
      if(rows.any((r)=>r is! Map || r['tenant_id']!=tenant || r['id'] is! String || (r['id'] as String).isEmpty)){
        throw StateError('تعذر التحقق من ملكية بيانات الأرشيف');
      }
      if(receive==null && LocalDbService.storesOnlyLocally(tenant))return;
      for (final row in rows) {
        final id = row['id'];
        if (row['tenant_id'] != tenant || id is! String || id.isEmpty) continue;
        if (receive != null) {
          receive(
            id,
            sales
                ? _mapRowToInvoice(row).toJson()
                : _mapRowToCustomer(row).toJson(),
          );
          continue;
        }
        if (sales) {
          final box = LocalDbService.getBox<SalesInvoiceModel>('sales');
          if (!box.containsKey(id)) await box.put(id, _mapRowToInvoice(row));
        } else {
          final box = LocalDbService.getBox<CustomerModel>('customers');
          if (!box.containsKey(id) && pending!.accepts(id,tenant,null)) {
            await box.put(id, _mapRowToCustomer(row));
          }
        }
      }
      if (rows.length < 250) break;
      final cursor=rows.last['id'] as String;
      if(cursor==after)throw StateError('تعذر متابعة الأرشيف');
      after=cursor;
    }
  }

  SalesInvoiceModel _mapRowToInvoice(Map<String, dynamic> r) {
    final dateStr = r['created_at'] ?? r['date'];
    final date = dateStr != null
        ? DateTime.tryParse(dateStr.toString()) ?? DateTime.now()
        : DateTime.now();
    final itemsRaw = r['items'];
    List<SalesItem> items = [];
    if (itemsRaw is List) {
      items = itemsRaw
          .map((e) => SalesItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    return SalesInvoiceModel(
      id: r['id'] as String? ?? '',
      tenantId: r['tenant_id'] as String? ?? r['tenantId'] as String? ?? '',
      receiptNumber:
          r['invoice_number'] as String? ??
          r['receipt_number'] as String? ??
          r['receiptNumber'] as String? ??
          '',
      items: items,
      totalAmount:
          (r['total'] as num? ??
                  r['total_amount'] as num? ??
                  r['subtotal'] as num? ??
                  0.0)
              .toDouble(),
      discountAmount:
          (r['discount'] as num? ?? r['discount_amount'] as num? ?? 0.0)
              .toDouble(),
      date: date,
      customerId: r['customer_id'] as String? ?? r['customerId'] as String?,
      customerName:
          r['customer_name'] as String? ?? r['customerName'] as String?,
      isReturned: r['is_returned'] as bool? ?? r['status'] == 'returned',
      status: r['status'] == 'draft'
          ? SalesInvoiceStatus.draft
          : SalesInvoiceStatus.finalized,
      sessionName: r['notes'] as String? ?? r['sessionName'] as String?,
      pointsRedeemed: (r['points_redeemed'] as num? ?? 0).toInt(),
      paidAmount: (r['paid_amount'] as num? ?? 0.0).toDouble(),
      addedBy: r['cashier_name'] as String? ?? r['addedBy'] as String?,
      addedById: r['cashier_id'] as String? ?? r['addedById'] as String?,
    );
  }

  CustomerModel _mapRowToCustomer(Map<String, dynamic> r) {
    final createdStr = r['created_at'] ?? r['createdAt'];
    return CustomerModel(
      id: r['id'] as String? ?? '',
      tenantId: r['tenant_id'] as String? ?? r['tenantId'] as String? ?? '',
      name: r['name'] as String? ?? '',
      phoneNumber:
          r['phone_number'] as String? ?? r['phoneNumber'] as String? ?? '',
      balance: (r['balance'] as num? ?? 0.0).toDouble(),
      createdAt: createdStr != null
          ? DateTime.tryParse(createdStr.toString()) ?? DateTime.now()
          : DateTime.now(),
      address: r['address'] as String?,
      loyaltyPoints: (r['loyalty_points'] as num? ?? 0).toInt(),
    );
  }
}
