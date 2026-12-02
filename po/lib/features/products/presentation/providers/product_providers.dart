import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import '../../../../core/providers/tenant_provider.dart';
import '../../data/product_repository.dart';

// Using FutureProvider instead of StreamProvider for REST
final productsFutureProvider = FutureProvider.autoDispose((ref) async {
  final repo = ref.watch(productRepositoryProvider);
  final tenantId = ref.watch(tenantIdProvider);
  ref.watch(productStockVersionProvider);
  if (tenantId.isEmpty) return <ProductModel>[];
  final cloud = ref.watch(tenantProvider).value?.isPosCloudAllowed ?? false;
  final products = await repo.getProducts(tenantId, limit:100);
  if (ref.mounted && cloud) {
    final timer=Timer(const Duration(seconds:15),ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return products;
});

class PagedProductsState {
  final List<ProductModel> products;
  final bool isLoadingMore;
  final bool hasMore;
  final String? lastDocId;
  final String? error;

  PagedProductsState({
    required this.products,
    this.isLoadingMore = false,
    this.hasMore = true,
    this.lastDocId,
    this.error,
  });

  PagedProductsState copyWith({
    List<ProductModel>? products,
    bool? isLoadingMore,
    bool? hasMore,
    String? lastDocId,
    String? error,
  }) {
    return PagedProductsState(
      products: products ?? this.products,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMore: hasMore ?? this.hasMore,
      lastDocId: lastDocId ?? this.lastDocId,
      error: error ?? this.error,
    );
  }
}

final pagedInventoryProductsProvider = NotifierProvider.autoDispose<PagedProductsNotifier, PagedProductsState>(PagedProductsNotifier.new);
final pagedGeneralProductsProvider = NotifierProvider.autoDispose<PagedProductsNotifier, PagedProductsState>(PagedProductsNotifier.new);

class PagedProductsNotifier extends Notifier<PagedProductsState> {
  int _generation = 0;
  @override
  PagedProductsState build() {
    final tenant = ref.watch(tenantIdProvider);
    ref.watch(productStockVersionProvider);
    final cloud = ref.watch(tenantProvider).value?.isPosCloudAllowed ?? false;
    final generation = ++_generation;
    ref.onDispose(() { _generation++; });
    if (cloud) {
      final timer = Timer.periodic(const Duration(seconds:15), (_) {
        if (!state.isLoadingMore) loadInitial();
      });
      ref.onDispose(timer.cancel);
    }
    if (tenant.isNotEmpty) Future.microtask(() {
      if (generation == _generation) loadInitial();
    });
    return PagedProductsState(products: []);
  }

  Future<void> loadInitial() => _load(false);
  Future<void> loadMore() => _load(true);

  Future<void> _load(bool more) async {
    if (more && (!state.hasMore || state.isLoadingMore)) return;
    final generation = ++_generation;
    final tenant = ref.read(tenantIdProvider);
    final limit = more || state.products.length < 50 ? 50 : state.products.length;
    final previous = state;
    state = state.copyWith(isLoadingMore:true);
    try {
      final page = await ref.read(productRepositoryProvider).getProductsPaginated(tenant,
          limit:limit, lastDocId:more ? previous.lastDocId : null);
      if (generation != _generation) return;
      state = PagedProductsState(products:[if(more) ...previous.products, ...page.products],
          lastDocId:page.lastDocId, hasMore:page.products.length >= limit);
    } catch(e) {
      if (generation == _generation) state = previous.copyWith(isLoadingMore:false,error:e.toString());
    }
  }

  void updateProductInState(ProductModel updated) {
    final list = [...state.products];
    final idx = list.indexWhere((p) => p.id == updated.id);
    if (idx != -1) {
      list[idx] = updated;
      state = state.copyWith(products:list);
    }
  }
}
final productSearchQueryProvider = NotifierProvider<ProductSearchQuery, String>(ProductSearchQuery.new);

class ProductSearchQuery extends Notifier<String> {
  @override
  String build() => '';
  void set(String val) => state = val;
}

final filteredProductsProvider = FutureProvider.autoDispose<List<ProductModel>>((ref) async {
  final query = ref.watch(productSearchQueryProvider).toLowerCase();
  final allProducts = await ref.watch(productsFutureProvider.future);

  if (query.isEmpty) {
    return allProducts;
  } else {
    return allProducts.where((p) {
      return p.name.toLowerCase().contains(query) || 
             (p.barcode != null && p.barcode!.toLowerCase().contains(query));
    }).toList();
  }
});

final archivedProductsProvider = Provider.autoDispose((ref) {
  final productsAsync = ref.watch(productsFutureProvider);
  final tenant = ref.watch(tenantIdProvider);
  return productsAsync.whenData((_) {
    return ref.read(productRepositoryProvider).box.values.where((p) => p.tenantId == tenant && p.isArchived).toList();
  });
});

final categoryListProvider = Provider.autoDispose((ref) {
  final productsAsync = ref.watch(productsFutureProvider);
  return productsAsync.whenData((products) {
    return products.map((p) => p.category).toSet().toList()..sort();
  });
});

final lowStockProductsProvider = Provider.autoDispose((ref) {
  final productsAsync = ref.watch(productsFutureProvider);
  return productsAsync.whenData((products) {
    return products.where((p) {
      if (p.isArchived) return false;
      final threshold = p.minStockLevel ?? 5;
      return p.stockQuantity <= threshold;
    }).toList();
  });
});

final nearExpiryProductsProvider = Provider.autoDispose((ref) {
  final productsAsync = ref.watch(productsFutureProvider);
  return productsAsync.whenData((products) {
    final now = DateTime.now();
    final thirtyDaysLater = now.add(const Duration(days: 30));
    return products.where((p) {
      if (p.expiryDate == null || p.isArchived) return false;
      return p.expiryDate!.isBefore(thirtyDaysLater);
    }).toList();
  });
});

final productCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final repo = ref.watch(productRepositoryProvider);
  final tenantId = ref.watch(tenantIdProvider);
  if (tenantId.isEmpty) return 0;
  return await repo.getProductCount(tenantId);
});

final inventoryValuationProvider = Provider.autoDispose((ref) {
  final productsAsync = ref.watch(productsFutureProvider);
  return productsAsync.whenData((products) {
    double totalValue = 0;
    for (final p in products) {
      if (p.isArchived) continue;
      totalValue += (p.stockQuantity * (p.purchasePrice ?? 0));
    }
    return totalValue;
  });
});

final totalProfitPotentialProvider = Provider.autoDispose((ref) {
  final productsAsync = ref.watch(productsFutureProvider);
  return productsAsync.whenData((products) {
    double totalProfit = 0;
    for (final p in products) {
      if (p.isArchived) continue;
      final cost = p.purchasePrice ?? 0;
      if (cost > 0) {
        totalProfit += (p.stockQuantity * (p.price - cost));
      }
    }
    return totalProfit;
  });
});
