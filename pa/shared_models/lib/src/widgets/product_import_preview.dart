import 'package:flutter/material.dart';
import '../models/product_model.dart';
import '../models/product_variant.dart';
import '../services/catalog_undo.dart';

Future<bool> confirmProductImport(
  BuildContext context,
  List<ProductModel> changes,
  Map<String, ProductModel> existing,
  int unchanged,
) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('مراجعة تغييرات الاستيراد'),
          content: SizedBox(
            width: 480,
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: changes.length + 1,
              separatorBuilder: (_, __) => const Divider(),
              itemBuilder: (_, i) {
                if (i == changes.length)
                  return Text('منتجات دون تغيير: $unchanged');
                final next = changes[i], before = existing[next.id];
                final fields = productImportDifferences(before, next);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      before == null ? 'منتج جديد: ${next.name}' : next.name,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    for (final field in fields) Text(field),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تأكيد وحفظ'),
            ),
          ],
        ),
      ) ??
      false;
}

List<String> productImportDifferences(ProductModel? old, ProductModel next) {
  String show(dynamic v) => v == null || v == ''
      ? '—'
      : v is List
      ? v.join('، ')
      : v.toString();
  const labels = {
    'name': 'الاسم',
    'barcode': 'الباركود',
    'stockQuantity': 'المخزون',
    'price': 'سعر البيع',
    'purchasePrice': 'سعر الشراء',
    'wholesalePrice': 'سعر الجملة',
    'category': 'القسم',
    'description': 'الوصف',
    'colors': 'الأصناف',
    'sizes': 'الأحجام',
    'unit': 'الوحدة',
    'minStockLevel': 'حد التنبيه',
  };
  final before = old?.toJson() ?? {}, after = next.toJson();
  final lines = <String>[];
  void add(String label, dynamic a, dynamic b) {
    if (!CatalogUndo.sameValue(a, b))
      lines.add(
        old == null
            ? '$label: ${show(b)}'
            : '$label: من ${show(a)} إلى ${show(b)}',
      );
  }

  for (final e in labels.entries) {
    add(e.value, before[e.key], after[e.key]);
  }
  Map<String, dynamic> details(List<ProductVariant> rows) {
    final fields = <String, dynamic>{};
    for (final row in rows) {
      final name = [
        row.color,
        row.size,
      ].where((s) => s != 'Default').join(' / ');
      final prefix = name.isEmpty ? 'الصنف الافتراضي' : name;
      fields['كمية $prefix'] = row.stock;
      fields['سعر $prefix'] = row.price;
      for (final loc in row.storageLocations) {
        final key = [
          prefix,
          loc.warehouseName,
          loc.shelf,
          loc.box,
          loc.batchNumber,
          loc.receivedAt?.toIso8601String(),
          loc.expiryDate?.toIso8601String(),
        ].whereType<String>().where((s) => s.isNotEmpty).join(' / ');
        fields['كمية $key'] = loc.quantity;
        fields['سعر $key'] = loc.priceOverride;
      }
    }
    return fields;
  }

  final a = details(old?.variants ?? []), b = details(next.variants);
  for (final key in {...a.keys, ...b.keys}) {
    add(key, a[key], b[key]);
  }
  return lines;
}
