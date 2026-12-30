import '../../../core/services/ledger_refresh.dart';
import 'package:uuid/uuid.dart';
import '../../../core/services/previous_ledger.dart';
import '../../../core/services/cashier_stock_service.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../core/services/firestore_rest_service.dart';
import '../../../core/services/local_db_service.dart';
import '../../../core/models/sync_queue_item.dart';
import '../../products/data/product_repository.dart';

String saleReference(SalesInvoiceModel sale) =>
    sale.receiptNumber.trim().isEmpty ? sale.id : sale.receiptNumber.trim();

String normalizeReceipt(String value) => value
    .replaceAll(RegExp(r'[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069\ufeff]'), '')
    .trim()
    .replaceFirst(RegExp(r'^#\s*'), '')
    .replaceAllMapped(RegExp('[٠-٩۰-۹]'), (m) => (m[0]!.codeUnitAt(0) & 15).toString());

SalesInvoiceModel? findReceipt(Iterable<SalesInvoiceModel> sales, String tenant, String input) {
  final key = normalizeReceipt(input);
  if (key.isEmpty || tenant.isEmpty) return null;
  SalesInvoiceModel? match;
  for (final sale in sales) {
    if (sale.tenantId != tenant || sale.status != SalesInvoiceStatus.finalized) continue;
    if (normalizeReceipt(sale.receiptNumber) != key && sale.id != key) continue;
    if (match != null) throw const FormatException('رقم مكرر. افتح الفاتورة المطلوبة من سجل المبيعات وراجع تاريخها.');
    match = sale;
  }
  return match;
}

final salesRepositoryProvider = Provider((ref) => SalesRepository(ref));

SalesItem returnedLine(SalesItem item, int quantity) => SalesItem(
  productId: item.productId, productName: item.productName,
  quantity: quantity, unitPrice: item.unitPrice, category: item.category,
  variantColor: item.variantColor, variantSize: item.variantSize,
  warehouseName: item.warehouseName, shelf: item.shelf, box: item.box,
  batchNumber: item.batchNumber, expiryDate: item.expiryDate,
  discount: item.quantity > 0 ? item.discount * quantity / item.quantity : 0,
);

String saleWarehouse(SalesItem item) => item.warehouseName ?? 'المخزن الرئيسي';

class SalesRepository {
  static final _returning = <(String, String)>{};
  final Ref _ref;
  FirestoreRestService get _restService => _ref.read(firestoreRestServiceProvider);

  SalesRepository(this._ref);

  Box<SalesInvoiceModel> get _salesBox => LocalDbService.getBox<SalesInvoiceModel>('sales');
  Box<CustomerModel> get _customerBox => LocalDbService.getBox<CustomerModel>('customers');
  Box<ProductModel> get _productBox => LocalDbService.getBox<ProductModel>('products');
  Box<TenantModel> get _tenantBox => LocalDbService.getBox<TenantModel>('tenants');

  Future<CustomerModel?> getCustomerById(String tenantId, String customerId) async {
    // Check local first
    final cached = _customerBox.get(customerId);
    if (tenantId.trim().isEmpty || customerId.isEmpty) return null;
    if (cached != null) return cached.tenantId == tenantId ? cached : null;

    if (LocalDbService.storesOnlyLocally(tenantId)) return null;
    final guard=LedgerRefresh(tenantId,'customers',_customerBox);
    bool canCache(CustomerModel c) {
      guard.capturePending();
      return c.id==customerId && !LocalDbService.storesOnlyLocally(tenantId) &&
          guard.accepts(c.id,c.tenantId,_customerBox.get(c.id)?.tenantId);
    }

    try {
      if (customerId.startsWith('user_')) {
        final userId = customerId.replaceFirst('user_', '');
        final data = await _restService.getDocument('users/$userId');
        if (data == null || data['tenantId'] != tenantId) return null;
        
        final user = UserModel.fromJson(data);
        final customer = CustomerModel(
          id: 'user_${user.id}',
          name: user.name ?? user.email.split('@').first,
          phoneNumber: user.phone ?? user.email,
          balance: user.balance,
          loyaltyPoints: user.loyaltyPoints,
          tenantId: tenantId,
          createdAt: user.createdAt,
        );
        if (!canCache(customer)) return null;
        await _customerBox.put(customer.id, customer);
        return customer;
      }
      
      final data = await _restService.getDocument('customers/$customerId');
      if (data == null || data['tenantId'] != tenantId) return null;
      final customer = CustomerModel.fromJson(data);
      if (!canCache(customer)) return null;
      await _customerBox.put(customer.id, customer);
      return customer;
    } catch (e) {
      return null;
    }
  }

  Future<List<SalesInvoiceModel>> getRecentSales(String tenantId, {int limit = 50}) async {
    final cached = _salesBox.values
        .where((s) => s.tenantId == tenantId)
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    
    final result = cached.take(limit).toList();
    
    if (LocalDbService.storesOnlyLocally(tenantId)) return result;

    // Background fetch from remote
    _fetchRecentSalesRemote(tenantId, limit);
    PreviousLedger().readMissing(tenantId,'sales_invoices').catchError((Object e){debugPrint('Legacy ledger: $e');});
    
    return result;
  }

  Future<void> _fetchRecentSalesRemote(String tenantId, int limit) async {
    try {
      final guard=LedgerRefresh(tenantId,'sales_invoices',_salesBox);
      final query = {
        'where': {
          'fieldFilter': {
            'field': {'fieldPath': 'tenantId'},
            'op': 'EQUAL',
            'value': {'stringValue': tenantId}
          }
        },
        'orderBy': [
          {'field': {'fieldPath': 'date'}, 'direction': 'DESCENDING'}
        ],
        'limit': limit,
      };
      final results = await _restService.runQuery('sales_invoices', query);
      final remoteInvoices = results.map((data) => SalesInvoiceModel.fromJson(data)).toList();
      if (LocalDbService.storesOnlyLocally(tenantId)) return;
      guard.capturePending();
      final incoming={
        for(final inv in remoteInvoices)
          if(guard.accepts(inv.id,inv.tenantId,_salesBox.get(inv.id)?.tenantId)) inv.id:inv,
      };
      if(incoming.isNotEmpty) await _salesBox.putAll(incoming);
    } catch (e) {
      debugPrint('Error background fetching sales: $e');
    }
  }

  Future<Map<String, dynamic>> _invoiceQueueData(SalesInvoiceModel invoice) async {
    final data = invoice.toJson();
    if (await _ref.read(cashierStockProvider).linked(invoice.tenantId)) {
      final movements = CashierStockService.movements(invoice, (id) => _productBox.get(id));
      if (movements.isNotEmpty) data['_stockMovements'] = movements;
    }
    return data;
  }

  bool _sameShop(String? existing, String shop) => existing == null || existing == shop;

  void _checkSaleScope(String shop, SalesInvoiceModel sale, Iterable<SalesItem> items) {
    if (shop.trim().isEmpty || sale.tenantId != shop ||
        !_sameShop(_salesBox.get(sale.id)?.tenantId, shop) ||
        (sale.customerId != null && !_sameShop(_customerBox.get(sale.customerId)?.tenantId, shop)) ||
        items.any((item) => item.productId.isNotEmpty &&
            !_sameShop(_productBox.get(item.productId)?.tenantId, shop))) {
      throw StateError('تعارض في بيانات المتجر. لم تُسجّل الحركة.');
    }
  }

  Future<String> saveInvoice(String tenantId, SalesInvoiceModel invoice) async {
    final invoiceId = invoice.id.isEmpty ? DateTime.now().millisecondsSinceEpoch.toString() : invoice.id;
    final receiptNumber = invoice.receiptNumber.isEmpty 
          ? DateTime.now().millisecondsSinceEpoch.toString() 
          : invoice.receiptNumber;

    final finalInvoice = invoice.copyWith(
      id: invoiceId,
      receiptNumber: receiptNumber,
      tenantId: tenantId,
    );

    _checkSaleScope(tenantId, finalInvoice, finalInvoice.items);
    // 1. Save locally first
    await _salesBox.put(invoiceId, finalInvoice);

    // 2. Update local stock and customer balance
    await _updateLocalStateForSale(tenantId, finalInvoice);

    if (LocalDbService.storesOnlyLocally(tenantId)) return 'حُفظت الفاتورة على هذا الجهاز';

    // 3. Queue for sync
    await LocalDbService.addToSyncQueue(
      collectionPath: 'sales_invoices/$invoiceId', 
      data: await _invoiceQueueData(finalInvoice),
      action: invoice.id.isNotEmpty ? SyncAction.update : SyncAction.create
    );
    
    // Note: In a real system, the server-side would handle stock deduction.
    // But since we are using Firestore REST, we might need to queue stock updates too 
    // OR have a cloud function do it.
    // Here we'll queue them individually for the REST service to process.
    for (final item in finalInvoice.items) {
      if (item.productId.isEmpty) continue;
      final product = _productBox.get(item.productId);
      if (product != null && product.tenantId == tenantId) {
        await LocalDbService.addToSyncQueue(
          collectionPath: 'products/${item.productId}', 
          data: product.toJson(), // We already updated product locally in step 2
          action: SyncAction.update
        );
      }
    }

    if (finalInvoice.customerId != null) {
      final customer = _customerBox.get(finalInvoice.customerId);
      if (customer != null && customer.tenantId == tenantId) {
        await LocalDbService.addToSyncQueue(
          collectionPath: 'customers/${finalInvoice.customerId}', 
          data: customer.toJson(),
          action: SyncAction.update
        );
      }
    }
    final pending = LocalDbService.getBox<SyncQueueItem>('sync_queue').values.any((i) =>
      i.collectionPath == 'sales_invoices/$invoiceId' && i.data['tenantId'] == tenantId);
    if (!(_tenantBox.get(tenantId)?.isPosCloudAllowed ?? false)) return 'حُفظت الفاتورة على هذا الجهاز';
    return pending ? 'حُفظت الفاتورة على الجهاز وتنتظر المزامنة' : 'حُفظت الفاتورة وتمت مزامنتها';
  }

  Future<void> _updateLocalStateForSale(String tenantId, SalesInvoiceModel invoice) async {
    final productRepo = _ref.read(productRepositoryProvider);
    
    // 1. Update Stocks
    for (final item in invoice.items) {
      if (item.productId.isEmpty) continue;
      
      try {
        await productRepo.updateStock(
          tenantId, 
          item.productId, 
          -item.quantity.toInt(), invoiceMovement:true, backupWithInvoice:true, // Backup follows the invoice in the queue.
          color: item.variantColor,
          size: item.variantSize,
          warehouseName: item.warehouseName ?? 'المخزن الرئيسي',
        );
      } catch (e) {
        debugPrint('OFFLINE STOCK UPDATE ERROR for ${item.productName}: $e');
      }
    }

    // 2. Update Customer Balance and Points
    if (invoice.customerId != null) {
      final customer = _customerBox.get(invoice.customerId);
      if (customer != null && customer.tenantId == tenantId) {
        final tenant = _tenantBox.get(tenantId) ?? TenantModel(id: '', name: 'Local', adminIds: const [], createdAt: DateTime.now());
        
        final pointsValue = invoice.pointsRedeemed * tenant.pointsToCurrencyRatio;
        final netTotal = invoice.totalAmount - invoice.discountAmount - pointsValue;
        final debt = netTotal - invoice.paidAmount;
        
        final pointsAwarded = (invoice.paidAmount * tenant.purchasePointsPercent).floor();
        final netPointsChange = pointsAwarded - invoice.pointsRedeemed;

        await _customerBox.put(invoice.customerId!, customer.copyWith(
          loyaltyPoints: customer.loyaltyPoints + netPointsChange.toInt(),
          balance: (customer.balance) + debt,
        ));
      }
    }
  }

  Future<void> processReturnAndExchange({
    required String tenantId,
    required SalesInvoiceModel originalInvoice,
    required List<SalesItem> returnedItems,
    required List<SalesItem> exchangeItems,
    required double totalReturnAmount,
    required double totalExchangeAmount,
    String? staffName, String? staffId,
  }) async {
    final key = (tenantId, normalizeReceipt(saleReference(originalInvoice)));
    if (!_returning.add(key)) throw StateError('إرجاع الفاتورة قيد التنفيذ');
    try {
      await _postReturn(
        tenantId: tenantId, originalInvoice: originalInvoice,
        returnedItems: List.unmodifiable(returnedItems), exchangeItems: List.unmodifiable(exchangeItems),
        totalReturnAmount: totalReturnAmount, totalExchangeAmount: totalExchangeAmount,
        staffName: staffName, staffId: staffId,
      );
    } finally {
      _returning.remove(key);
    }
  }

  Future<void> _postReturn({
    required String tenantId,
    required SalesInvoiceModel originalInvoice,
    required List<SalesItem> returnedItems,
    required List<SalesItem> exchangeItems,
    required double totalReturnAmount,
    required double totalExchangeAmount,
    String? staffName, String? staffId,
  }) async {
    if (tenantId.isEmpty || originalInvoice.tenantId != tenantId ||
        originalInvoice.isReturned || originalInvoice.status != SalesInvoiceStatus.finalized) {
      throw StateError('اختر فاتورة بيع أصلية لهذا المتجر');
    }
    final productRepo = _ref.read(productRepositoryProvider);

    _checkSaleScope(tenantId, originalInvoice, [...returnedItems, ...exchangeItems]);
    // Validate the whole return before recording any local or cloud movement.
    if (!totalReturnAmount.isFinite || totalReturnAmount < 0 ||
        !totalExchangeAmount.isFinite || totalExchangeAmount < 0 ||
        (returnedItems.isEmpty && totalReturnAmount != 0) ||
        (exchangeItems.isEmpty && totalExchangeAmount != 0) ||
        (returnedItems.isEmpty && exchangeItems.isEmpty) ||
        exchangeItems.any((i) => i.quantity <= 0)) {
      throw StateError('تحقق من كميات ومبالغ الإرجاع والاستبدال');
    }
    // Keep the aggregate cap for legacy returns with no warehouse field.
    final remaining = <(String, String?, String?), int>{};
    final byWarehouse = <(String, String?, String?, String), int>{};
    (String, String?, String?, String) location(SalesItem i) =>
        (i.productId, i.variantColor, i.variantSize, saleWarehouse(i));
    for (final item in originalInvoice.items) {
      final key = (item.productId, item.variantColor, item.variantSize);
      byWarehouse.update(location(item), (n) => n + item.quantity, ifAbsent: () => item.quantity);
      remaining.update(key, (n) => n + item.quantity, ifAbsent: () => item.quantity);
    }
    for (final prior in getPreviousReturnsForInvoice(tenantId, saleReference(originalInvoice))) {
      for (final item in prior.items) {
        final key = (item.productId, item.variantColor, item.variantSize);
        final place = location(item);
        byWarehouse[place] = (byWarehouse[place] ?? 0) - item.quantity;
        remaining[key] = (remaining[key] ?? 0) - item.quantity;
      }
    }
    for (final item in returnedItems) {
      final key = (item.productId, item.variantColor, item.variantSize);
      final available = remaining[key] ?? 0;
      final place = location(item);
      final local = byWarehouse[place] ?? 0;
      if (item.quantity <= 0 || item.quantity > available || item.quantity > local) {
        throw StateError('كمية الإرجاع غير صالحة للصنف ${item.productName}');
      }
      byWarehouse[place] = local - item.quantity;
      remaining[key] = available - item.quantity;
    }

    // 1. Create a "Return Invoice" record for financial reports
    if (returnedItems.isNotEmpty) {
      final returnInvoice = originalInvoice.copyWith(
        addedBy: staffName ?? 'غير مسجل', addedById: staffId ?? '',
        id: 'RET-${const Uuid().v4()}',
        receiptNumber: 'RET-${saleReference(originalInvoice)}',
        items: returnedItems, discountAmount: 0, pointsRedeemed: 0,
        totalAmount: totalReturnAmount,
        paidAmount: totalReturnAmount, // Considered as "paid back" or credited
        date: DateTime.now(),
        isReturned: true, // This flag triggers the deduction in ReportRepository
        status: SalesInvoiceStatus.finalized,
      );
      await _salesBox.put(returnInvoice.id, returnInvoice);
      
      if (!LocalDbService.storesOnlyLocally(tenantId)) {
        await LocalDbService.addToSyncQueue(
          collectionPath: 'sales_invoices/${returnInvoice.id}', 
          data: await _invoiceQueueData(returnInvoice),
          action: SyncAction.create
        );
      }
    }

    // 2. Return stock to inventory
    for (final item in returnedItems) {
      if (item.productId.isEmpty) continue;
      
      await productRepo.returnStock(
        tenantId, 
        item.productId, 
        item.quantity.toInt(),
        color: item.variantColor,
        size: item.variantSize,
        warehouseName: item.warehouseName ?? 'المخزن الرئيسي',
      );
    }

    // 3. Process Exchange (as a new sale)
    if (exchangeItems.isNotEmpty) {
      final exchangeInvoice = originalInvoice.copyWith(
        id: 'EX-${const Uuid().v4()}',
        receiptNumber: 'EX-${saleReference(originalInvoice)}',
        items: exchangeItems, discountAmount: 0, pointsRedeemed: 0,
        totalAmount: totalExchangeAmount,
        paidAmount: totalReturnAmount.clamp(0, totalExchangeAmount),
        date: DateTime.now(),
        isReturned: false,
        status: SalesInvoiceStatus.finalized,
        addedBy: staffName ?? 'غير مسجل',
        addedById: staffId ?? '',
      );
      await saveInvoice(tenantId, exchangeInvoice);
    }

    // saveInvoice already posted any positive debt. Only excess credit remains.
    final netDiff = totalExchangeAmount - totalReturnAmount;
    if (originalInvoice.customerId != null && netDiff < 0) {
      final customer = _customerBox.get(originalInvoice.customerId);
      if (customer != null && customer.tenantId == tenantId) {
        final updatedCustomer = customer.copyWith(balance: customer.balance + netDiff);
        await _customerBox.put(originalInvoice.customerId!, updatedCustomer);
        
        if (!LocalDbService.storesOnlyLocally(tenantId)) {
          await LocalDbService.addToSyncQueue(
            collectionPath: 'customers/${originalInvoice.customerId}', 
            data: updatedCustomer.toJson(), 
            action: SyncAction.update
          );
        }
      }
    }
  }

  Future<List<SalesInvoiceModel>> getSalesByShift(String tenantId, String shiftId) async {
    return _salesBox.values.where((s) => s.tenantId == tenantId && s.shiftId == shiftId).toList();
  }
  Future<SalesInvoiceModel?> getInvoiceByReceiptNumber(String tenantId, String receiptNumber) async {
    return findReceipt(_salesBox.values, tenantId, receiptNumber);
  }

  Future<List<SalesInvoiceModel>> getSalesByCustomer(String tenantId, String customerId) async {
    return _salesBox.values.where((s) => s.tenantId == tenantId && s.customerId == customerId).toList();
  }

  List<SalesInvoiceModel> getPreviousReturnsForInvoice(String tenantId, String receiptNumber) {
    return _salesBox.values.where((s) => 
      s.tenantId == tenantId && 
      s.isReturned && 
      normalizeReceipt(s.receiptNumber) == 'RET-${normalizeReceipt(receiptNumber)}'
    ).toList();
  }
}

