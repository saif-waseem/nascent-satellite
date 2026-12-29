import 'dart:convert';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:uuid/uuid.dart';
import '../../data/sales_repository.dart';
import '../../../products/data/product_repository.dart';
import '../../../../../core/providers/tenant_provider.dart';
import '../../../../../core/services/firestore_rest_service.dart';

final checkoutBusyProvider = NotifierProvider<CheckoutBusy,bool>(CheckoutBusy.new);

class CheckoutBusy extends Notifier<bool> {
  @override
  bool build() => false;
  bool begin() {
    if (state) return false;
    state = true;
    return true;
  }
  void finish() { if(ref.mounted) state = false; }
}

class SalesSessionState {
  final List<SalesInvoiceModel> sessions;
  final int activeIndex;

  SalesSessionState({required this.sessions, required this.activeIndex});

  SalesInvoiceModel get activeInvoice => sessions[activeIndex];

  SalesSessionState copyWith({List<SalesInvoiceModel>? sessions, int? activeIndex}) {
    return SalesSessionState(
      sessions: sessions ?? this.sessions,
      activeIndex: activeIndex ?? this.activeIndex,
    );
  }
}

final salesSessionProvider = NotifierProvider<SalesSessionManager, SalesSessionState>(SalesSessionManager.new);

final selectedWarehouseProvider = NotifierProvider<SelectedWarehouse, String?>(SelectedWarehouse.new);

class SelectedWarehouse extends Notifier<String?> {
  @override
  String? build() { ref.watch(tenantIdProvider); return null; }
  void set(String? val) => state = val;
}

final warehousesMetaProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final tenantId = ref.watch(tenantIdProvider);
  if (tenantId == 'local_default' || tenantId.isEmpty) return const [];
  try {
    return await ref
        .read(firestoreRestServiceProvider)
        .getCollection('tenants/$tenantId/warehouses');
  } catch (_) {
    return const [];
  }
});

/// Single currency per warehouse, configured exclusively by Admin.
final activeBranchCurrencyProvider = NotifierProvider<ActiveBranchCurrency, String>(ActiveBranchCurrency.new);

class ActiveBranchCurrency extends Notifier<String> {
  @override
  String build() {
    final tenant = ref.watch(tenantProvider).value;
    final selectedWarehouse = ref.watch(selectedWarehouseProvider);
    final metaList = ref.watch(warehousesMetaProvider).asData?.value ?? const [];
    if (selectedWarehouse != null && selectedWarehouse.isNotEmpty) {
      final match = metaList
          .where((w) => (w['name'] as String?) == selectedWarehouse)
          .firstOrNull;
      final whCurrency = match?['currency'] as String?;
      if (whCurrency != null && whCurrency.trim().isNotEmpty) {
        return CurrencyDefaults.normalizeCurrency(whCurrency);
      }
    }
    return CurrencyDefaults.normalizeCurrency(
      tenant?.currencyUnit ?? CurrencyDefaults.forCountry(tenant?.countryCode),
    );
  }
}

final availableWarehousesProvider = FutureProvider<List<String>>((ref) async {
  final tenantId = ref.watch(tenantIdProvider);
  final warehouses = <String>{};
  final metaList = await ref.watch(warehousesMetaProvider.future);
  for (final w in metaList) {
    final name = (w['name'] as String? ?? '').trim();
    if (name.isNotEmpty) warehouses.add(name);
  }
  final products = await ref.watch(productRepositoryProvider).getProducts(tenantId);
  for (var product in products) {
    for (var variant in product.variants) {
      for (var loc in variant.storageLocations) {
        if (loc.warehouseName.trim().isNotEmpty) {
          warehouses.add(loc.warehouseName);
        }
      }
    }
  }
  return warehouses.toList()..sort();
});

class SalesSessionManager extends Notifier<SalesSessionState> {
  @override
  SalesSessionState build() {
    final tenantId = ref.watch(tenantIdProvider);
    final prefs = ref.read(sharedPreferencesProvider);
    
    // Load persisted state if exists
    final savedJson = prefs.getString('pos_sessions_$tenantId');
    if (savedJson != null) {
      try {
        final List<dynamic> decoded = jsonDecode(savedJson);
        final sessions = decoded.map((item) => SalesInvoiceModel.fromJson(item)).toList();
        final savedIndex = prefs.getInt('pos_active_index_$tenantId') ?? 0;
        
        if (sessions.isNotEmpty && sessions.every((draft) => draft.tenantId == tenantId)) {
           return SalesSessionState(
             sessions: sessions,
             activeIndex: savedIndex >= 0 && savedIndex < sessions.length ? savedIndex : 0,
           );
        }
      } catch (e) {
        // Fallback on error
      }
    }

    return SalesSessionState(
      sessions: [_createNewInvoice("وصل 1", tenantId)],
      activeIndex: 0,
    );
  }

  void _persist() {
    final tenantId = ref.read(tenantIdProvider);
    final prefs = ref.read(sharedPreferencesProvider);
    final json = jsonEncode(state.sessions.map((s) => s.toJson()).toList());
    prefs.setString('pos_sessions_$tenantId', json);
    prefs.setInt('pos_active_index_$tenantId', state.activeIndex);
  }

  static SalesInvoiceModel _createNewInvoice(String name, String tenantId) {
    return SalesInvoiceModel(
      id: const Uuid().v4(),
      tenantId: tenantId,
      receiptNumber: '',
      items: const [],
      totalAmount: 0.0,
      date: DateTime.now(),
      status: SalesInvoiceStatus.draft,
      sessionName: name,
    );
  }

  void addSession() {
    final tenantId = ref.read(tenantIdProvider);
    var nextNumber = 1;
    final names = state.sessions.map((s) => s.sessionName).toSet();
    while (names.contains('وصل $nextNumber')) { nextNumber++; }
    final newSession = _createNewInvoice("وصل $nextNumber", tenantId);
    state = state.copyWith(
      sessions: [...state.sessions, newSession],
      activeIndex: state.sessions.length,
    );
    _persist();
  }

  void setActiveIndex(int index) {
    state = state.copyWith(activeIndex: index);
    _persist();
  }

  void closeById(String id) {
    final index = state.sessions.indexWhere((s) => s.id == id);
    if (index >= 0) closeSession(index);
  }

  void closeSession(int index) {
    if (index < 0 || index >= state.sessions.length) return;
    if (state.sessions.length <= 1) {
      final tenantId = ref.read(tenantIdProvider);
      state = SalesSessionState(sessions: [_createNewInvoice("وصل 1", tenantId)], activeIndex: 0);
      _persist();
      return;
    }
    final newSessions = [...state.sessions]..removeAt(index);
    int nextActive = state.activeIndex;
    if (index < nextActive) nextActive--;
    if (nextActive >= newSessions.length) {
      nextActive = newSessions.length - 1;
    }
    state = state.copyWith(sessions: newSessions, activeIndex: nextActive);
    _persist();
  }

  void updateActiveInvoice(SalesInvoiceModel invoice) {
    final newSessions = [...state.sessions];
    newSessions[state.activeIndex] = invoice;
    state = state.copyWith(sessions: newSessions);
    _persist();
  }

  void addItemToActive(SalesItem item) {
    final warehouse = ref.read(selectedWarehouseProvider);
    final invoice = state.activeInvoice;
    // Match by ID AND variants (color/size) AND warehouse
    final existingIndex = invoice.items.indexWhere((i) => 
      i.productId == item.productId && 
      i.variantColor == item.variantColor && 
      i.variantSize == item.variantSize &&
      i.warehouseName == (item.warehouseName ?? warehouse) &&
      i.shelf == item.shelf && i.box == item.box &&
      i.batchNumber == item.batchNumber && i.expiryDate == item.expiryDate &&
      i.unitPrice == item.unitPrice
    );
    
    final itemWithWarehouse = item.warehouseName == null ? SalesItem(
      productId: item.productId,
      productName: item.productName,
      quantity: item.quantity,
      unitPrice: item.unitPrice,
      discount: item.discount,
      category: item.category,
      variantColor: item.variantColor,
      variantSize: item.variantSize,
      warehouseName: warehouse,
      shelf: item.shelf,
      box: item.box,
      batchNumber: item.batchNumber,
      expiryDate: item.expiryDate,
    ) : item;
    
    List<SalesItem> newItems;
    if (existingIndex < 0 && item.quantity <= 0) return;
    if (existingIndex >= 0) {
      if (invoice.items[existingIndex].quantity + item.quantity <= 0) return;
      newItems = [...invoice.items];
      final existing = newItems[existingIndex];
      newItems[existingIndex] = SalesItem(
        productId: existing.productId,
        productName: existing.productName,
        quantity: existing.quantity + item.quantity,
        unitPrice: item.unitPrice,
        discount: existing.discount + item.discount,
        category: existing.category,
        variantColor: existing.variantColor,
        variantSize: existing.variantSize,
        warehouseName: existing.warehouseName,
        shelf: item.shelf ?? existing.shelf,
        box: item.box ?? existing.box,
        batchNumber: item.batchNumber ?? existing.batchNumber,
        expiryDate: item.expiryDate ?? existing.expiryDate,
      );
    } else {
      newItems = [...invoice.items, itemWithWarehouse];
    }

    final newTotal = newItems.fold(0.0, (sum, i) => sum + i.totalPrice);
    updateActiveInvoice(invoice.copyWith(items: newItems, totalAmount: newTotal));
  }

  void updateItemDiscount(int index, double discountAmount) {
    final invoice = state.activeInvoice;
    if (index < 0 || index >= invoice.items.length) return;

    final newItems = [...invoice.items];
    final item = newItems[index];

    newItems[index] = SalesItem(
      productId: item.productId,
      productName: item.productName,
      quantity: item.quantity,
      unitPrice: item.unitPrice,
      discount: discountAmount,
      category: item.category,
      variantColor: item.variantColor,
      variantSize: item.variantSize,
      warehouseName: item.warehouseName,
      shelf: item.shelf, box: item.box, batchNumber: item.batchNumber, expiryDate: item.expiryDate,
    );

    final newTotal = newItems.fold(0.0, (sum, i) => sum + i.totalPrice);
    updateActiveInvoice(invoice.copyWith(items: newItems, totalAmount: newTotal));
  }

  void removeItemFromActive(int index) {
    final invoice = state.activeInvoice;
    final newItems = [...invoice.items]..removeAt(index);
    final newTotal = newItems.fold(0.0, (sum, i) => sum + i.totalPrice);
    updateActiveInvoice(invoice.copyWith(items: newItems, totalAmount: newTotal));
  }

  void clearActive() {
    final invoice = state.activeInvoice;
    updateActiveInvoice(invoice.copyWith(items: [], totalAmount: 0, discountAmount: 0));
  }

  void setCustomer(String? id, String? name) {
    // copyWith treats null as "unchanged"; explicitly clear the previous buyer.
    final current = state.activeInvoice;
    updateActiveInvoice(SalesInvoiceModel.fromJson({
      ...current.toJson(), 'customerId': id, 'customerName': name,
      if (current.customerId != id) 'pointsRedeemed': 0,
    }));
  }

  void setDiscount(double amount) {
    updateActiveInvoice(state.activeInvoice.copyWith(
      discountAmount: amount,
    ));
  }

  void setLoyaltyPoints(int points, double value) {
     updateActiveInvoice(state.activeInvoice.copyWith(
       pointsRedeemed: points,
       // We'll subtract the value of points from the total or just track it
       // Usually, the totalAmount in the model should be the FINAL amount.
     ));
  }
}

final salesListProvider = FutureProvider<List<SalesInvoiceModel>>((ref) async {
  final tenantId = ref.watch(tenantIdProvider);
  return await ref.watch(salesRepositoryProvider).getRecentSales(tenantId);
});
