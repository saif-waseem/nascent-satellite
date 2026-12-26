import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gd_lan/gd_lan.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import '../services/local_db_service.dart';
import '../../features/products/data/product_repository.dart';
import '../../features/sales/presentation/providers/sales_pos_provider.dart';

// Older unscoped Hive keys can coincide across shops. Never overwrite
// or delete a different shop's local sale, customer or product.
bool acceptCashierChange(String tenant, Object? existingTenant, Object? body) {
  if (body == null) return existingTenant == null || existingTenant == tenant;
  if (body is! Map ||
      (body['tenantId'] != null && body['tenantId'] != tenant)) {
    throw StateError('سجل الشبكة لا يتبع المتجر الحالي.');
  }
  if (existingTenant != null && existingTenant != tenant) {
    throw StateError(
      'تعارض معرّف محلي مع متجر آخر. احتفظ بنسخة من بيانات الجهاز وراجع السجل قبل المزامنة.',
    );
  }
  return true;
}

class CashierLanCache extends ConsumerStatefulWidget {
  final String tenant;
  final Widget child;
  const CashierLanCache({super.key, required this.tenant, required this.child});
  @override
  ConsumerState<CashierLanCache> createState() => _CashierLanCacheState();
}

class _CashierLanCacheState extends ConsumerState<CashierLanCache> {
  final subscriptions = <StreamSubscription>[];
  String? error;
  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    try {
      final lan = await LanSession.open(widget.tenant, 'pos');
      if (!mounted) return;
      void bind<T>(
        String remote,
        String local,
        T Function(Map<String, dynamic>) decode, {
        bool scoped = false,
      }) {
        final box = LocalDbService.getBox<T>(local);
        subscriptions.add(
          lan
              .watchChanges(remote)
              .asyncMap((rows) async {
                for (final row in rows) {
                  if (!mounted) return;
                  final id = scoped
                      ? '${widget.tenant}/${row['id']}'
                      : row['id'];
                  final existing = box.get(id);
                  final owner = scoped || existing == null
                      ? null
                      : (existing as dynamic).tenantId;
                  if (!acceptCashierChange(widget.tenant, owner, row['body']))
                    continue;
                  if (row['body'] == null) {
                    await box.delete(id);
                  } else {
                    final data = Map<String, dynamic>.from(row['body']);
                    if (!scoped) data['tenantId'] = widget.tenant;
                    await box.put(id, decode(data));
                  }
                }
                if (mounted && remote == 'products')
                  ref.read(productStockVersionProvider.notifier).increment();
                if (mounted && remote == 'sales')
                  ref.invalidate(salesListProvider);
              })
              .listen(
                (_) {},
                onError: (Object e) {
                  if (mounted) setState(() => error = e.toString());
                },
              ),
        );
      }

      bind<ProductModel>('products', 'products', ProductModel.fromJson);
      bind<CustomerModel>('customers', 'customers', CustomerModel.fromJson);
      bind<CategoryModel>(
        'categories',
        'categories',
        CategoryModel.fromJson,
        scoped: true,
      );
      bind<SalesInvoiceModel>('sales', 'sales', SalesInvoiceModel.fromJson);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  @override
  void dispose() {
    for (final sub in subscriptions) {
      sub.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => error == null
      ? widget.child
      : Scaffold(body: Center(child: Text(error!)));
}
