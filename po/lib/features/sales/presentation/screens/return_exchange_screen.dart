import '../widgets/receipt_copy.dart';
import 'package:flutter/material.dart';
import '../../../../core/providers/permissions_provider.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:shared_models/shared_models.dart' as sm;
import '../../data/sales_repository.dart';
import '../../../../core/providers/tenant_provider.dart';
import '../../../products/data/product_repository.dart';
import '../../../products/presentation/providers/product_providers.dart';
import '../../../../core/widgets/barcode_scanner_dialog.dart';
import '../widgets/variant_picker_dialog.dart';

class ReturnExchangeScreen extends HookConsumerWidget {
  const ReturnExchangeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final searchController = useTextEditingController();
    final searchedInvoice = useState<sm.SalesInvoiceModel?>(null);
    final isLoading = useState(false);
    final errorMessage = useState<String?>(null);

    // Maps original item index to returned quantity
    final returnQuantities = useState<Map<int, int>>({});
    // List of new items being bought in exchange
    final exchangeItems = useState<List<sm.SalesItem>>([]);

    final tenantId = ref.watch(tenantIdProvider);

    void searchInvoice([String? code]) async {
      final receiptNum = code ?? searchController.text.trim();
      if (receiptNum.trim().isEmpty || isLoading.value) return;
      searchedInvoice.value = null;
      
      if (code != null) searchController.text = code;
      
      isLoading.value = true;
      errorMessage.value = null;
      returnQuantities.value = {};
      exchangeItems.value = [];
      
      try {
        final result = await ref.read(salesRepositoryProvider).getInvoiceByReceiptNumber(tenantId, receiptNum);
        if (!context.mounted || ref.read(tenantIdProvider) != tenantId) return;
        if (result?.isReturned == true) {
          errorMessage.value = 'هذا وصل إرجاع. أدخل رقم فاتورة البيع الأصلية.';
        } else if (result == null) {
          errorMessage.value = "الرقم غير موجود في سجل هذا الجهاز. تحقق من الوصل ومزامنة المبيعات.";
          searchedInvoice.value = null;
        } else {
          searchedInvoice.value = result;
        }
      } catch (e) {
        if (context.mounted) errorMessage.value = e is FormatException ? e.message : 'تعذّر قراءة سجل المبيعات';
      } finally {
        if (context.mounted) isLoading.value = false;
      }
    }

    void showInvoiceScanner() async {
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => const BarcodeScannerDialog(),
      );
      if (result != null && result.isNotEmpty) {
        searchInvoice(result);
      }
    }

    // Calculations
    double totalReturnAmount = 0.0;
    if (searchedInvoice.value != null) {
      for (final entry in returnQuantities.value.entries) {
        final invoiceItem = searchedInvoice.value!.items[entry.key];
        totalReturnAmount += (invoiceItem.unitPrice * entry.value);
      }
    }

    double totalExchangeAmount = 0.0;
    for (final item in exchangeItems.value) {
      totalExchangeAmount += (item.unitPrice * item.quantity);
    }

    final netDifference = totalExchangeAmount - totalReturnAmount;

    void submitTransaction() async {
      if (searchedInvoice.value == null) return;
      if (returnQuantities.value.isEmpty && exchangeItems.value.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('الرجاء تحديد مواد للإرجاع أو الاستبدال')));
        return;
      }

      final returnedItemsList = <sm.SalesItem>[];
      for (final entry in returnQuantities.value.entries) {
        if (entry.value > 0) {
          final original = searchedInvoice.value!.items[entry.key];
          returnedItemsList.add(sm.SalesItem(
            productId: original.productId,
            productName: original.productName,
            quantity: entry.value,
            unitPrice: original.unitPrice,
            category: original.category,
            variantColor: original.variantColor,
            variantSize: original.variantSize,
            discount: original.discount,
          ));
        }
      }

      try {
        await ref.read(salesRepositoryProvider).processReturnAndExchange(
          tenantId: tenantId,
          originalInvoice: searchedInvoice.value!,
          staffName: ref.read(currentStaffProvider)?.name, staffId:ref.read(currentStaffProvider)?.id,
          returnedItems: returnedItemsList,
          exchangeItems: exchangeItems.value,
          totalReturnAmount: totalReturnAmount,
          totalExchangeAmount: totalExchangeAmount,
        );

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم تنفيذ الراجع والاستبدال بنجاح!'), backgroundColor: Colors.green));
          Navigator.pop(context);
        }
      } catch (e) {
        if (context.mounted) {
           ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل التنفيذ: $e'), backgroundColor: Colors.red));
        }
      }
    }

    final isMobile = MediaQuery.of(context).size.width < 800;

    return Scaffold(
      appBar: AppBar(title: const Text('إدارة الراجع والاستبدال')),
      body: isMobile 
        ? SingleChildScrollView(
            child: Column(
              children: [
                _buildLeftPanel(context, searchController, searchedInvoice, isLoading, errorMessage, returnQuantities, totalReturnAmount, showInvoiceScanner, searchInvoice),
                const Divider(),
                _buildRightPanel(context, exchangeItems, totalReturnAmount, totalExchangeAmount, netDifference, searchedInvoice, submitTransaction, ref),
              ],
            ),
          )
        : Row(
            children: [
              Expanded(flex: 1, child: _buildLeftPanel(context, searchController, searchedInvoice, isLoading, errorMessage, returnQuantities, totalReturnAmount, showInvoiceScanner, searchInvoice)),
              const VerticalDivider(width: 1),
              Expanded(flex: 1, child: _buildRightPanel(context, exchangeItems, totalReturnAmount, totalExchangeAmount, netDifference, searchedInvoice, submitTransaction, ref)),
            ],
          ),
    );
  }

  Widget _buildLeftPanel(BuildContext context, TextEditingController searchController, ValueNotifier<sm.SalesInvoiceModel?> searchedInvoice, ValueNotifier<bool> isLoading, ValueNotifier<String?> errorMessage, ValueNotifier<Map<int, int>> returnQuantities, double totalReturnAmount, VoidCallback showInvoiceScanner, VoidCallback onSearch) {
    return Container(
      padding: const EdgeInsets.all(16),
      color: Colors.white,
      height: MediaQuery.of(context).size.width < 800 ? null : double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('1. البحث عن الفاتورة الأصلية', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: searchController,
                  onSubmitted: (_) => onSearch(),
                  decoration: const InputDecoration(
                    hintText: 'رقم الوصل أو مسح باركود',
                    border: OutlineInputBorder(),
                    isDense: true,
                    prefixIcon: Icon(Icons.receipt_long),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                icon: const Icon(Icons.camera_alt),
                onPressed: showInvoiceScanner,
                tooltip: 'مسح باركود الوصل بالكاميرا',
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: onSearch,
                child: const Text('بحث'),
              ),
            ],
          ),
          if (isLoading.value) const Padding(padding: EdgeInsets.all(16.0), child: Center(child: CircularProgressIndicator())),
          if (errorMessage.value != null) Padding(padding: const EdgeInsets.all(16.0), child: Text(errorMessage.value!, style: const TextStyle(color: Colors.red))),
          const Divider(height: 32),
          if (searchedInvoice.value != null) ...[
            ReceiptCopy(searchedInvoice.value!),
            Text('الفاتورة الأصلية (${saleReference(searchedInvoice.value!)})', style: const TextStyle(fontWeight: FontWeight.bold)),
            Text('تاريخ: ${searchedInvoice.value!.date.toString().substring(0, 16)}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.width < 800 ? 300 : 500),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: searchedInvoice.value!.items.length,
                itemBuilder: (context, index) {
                  final item = searchedInvoice.value!.items[index];
                  final returningQty = returnQuantities.value[index] ?? 0;

                  return Consumer(
                    builder: (context, ref, _) {
                      final salesRepo = ref.watch(salesRepositoryProvider);
                      final tenantId = ref.watch(tenantIdProvider);
                      
                      // Calculate previous returns for this specific product in this invoice
                      final previousReturns = salesRepo.getPreviousReturnsForInvoice(tenantId, saleReference(searchedInvoice.value!));
                      int alreadyReturnedQty = 0;
                      for (final ret in previousReturns) {
                        for (final retItem in ret.items) {
                          if (retItem.productId == item.productId && 
                              retItem.variantColor == item.variantColor && 
                              retItem.variantSize == item.variantSize) {
                            alreadyReturnedQty += retItem.quantity.toInt();
                          }
                        }
                      }

                      final availableToReturn = (item.quantity - alreadyReturnedQty).clamp(0, 99999);
                      
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(8.0),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(item.productName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                    Text('المباع: ${item.quantity} | المسترجع سابقاً: $alreadyReturnedQty', style: const TextStyle(fontSize: 11, color: Colors.blueGrey)),
                                    Text('السعر: ${item.unitPrice} | متاح للإرجاع: $availableToReturn', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                  ],
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.remove_circle_outline, color: Colors.red),
                                    onPressed: returningQty > 0 ? () {
                                      final newMap = Map<int, int>.from(returnQuantities.value);
                                      newMap[index] = returningQty - 1;
                                      if (newMap[index] == 0) newMap.remove(index);
                                      returnQuantities.value = newMap;
                                    } : null,
                                  ),
                                  Text(returningQty.toString(), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                                  IconButton(
                                    icon: const Icon(Icons.add_circle_outline, color: Colors.green),
                                    onPressed: returningQty < availableToReturn ? () {
                                      final newMap = Map<int, int>.from(returnQuantities.value);
                                      newMap[index] = returningQty + 1;
                                      returnQuantities.value = newMap;
                                    } : null,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRightPanel(BuildContext context, ValueNotifier<List<sm.SalesItem>> exchangeItems, double totalReturnAmount, double totalExchangeAmount, double netDifference, ValueNotifier<sm.SalesInvoiceModel?> searchedInvoice, VoidCallback submitTransaction, WidgetRef ref) {
    return Container(
      padding: const EdgeInsets.all(16),
      color: Colors.grey[50],
      height: MediaQuery.of(context).size.width < 800 ? null : double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('2. إضافة عناصر بديلة (استبدال)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 12),
          _ExchangeProductSearch(onProductSelected: (item) {
             final newList = List<sm.SalesItem>.from(exchangeItems.value);
             newList.add(item);
             exchangeItems.value = newList;
          }, ref: ref),
          const SizedBox(height: 8),
          ConstrainedBox(
             constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.width < 800 ? 200 : 400),
             child: ListView.builder(
               shrinkWrap: true,
               itemCount: exchangeItems.value.length,
               itemBuilder: (context, index) {
                 final item = exchangeItems.value[index];
                 return ListTile(
                   dense: true,
                   title: Text(item.productName),
                   subtitle: Text('السعر: ${item.unitPrice} | الكمية: ${item.quantity}'),
                   trailing: IconButton(
                     icon: const Icon(Icons.delete, color: Colors.red, size: 20),
                     onPressed: () {
                       final newList = List<sm.SalesItem>.from(exchangeItems.value);
                       newList.removeAt(index);
                       exchangeItems.value = newList;
                     },
                   ),
                 );
               },
             ),
          ),
          const Divider(),
          const Text('الخلاصة المادية', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
          const SizedBox(height: 16),
          _SummaryRow('إجمالي المرتجع:', '${totalReturnAmount.toStringAsFixed(0)} IQD', Colors.red),
          _SummaryRow('إجمالي البدائل:', '${totalExchangeAmount.toStringAsFixed(0)} IQD', Colors.green),
          const Divider(),
          Container(
            padding: const EdgeInsets.all(8),
            color: netDifference > 0 ? Colors.orange[50] : (netDifference < 0 ? Colors.green[50] : Colors.grey[100]),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(netDifference > 0 ? 'المطلوب من الزبون الدفع:' : (netDifference < 0 ? 'المطلوب إرجاعه للزبون:' : 'لا يوجد فرق:'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                Text('${netDifference.abs().toStringAsFixed(0)} IQD', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: searchedInvoice.value == null ? null : submitTransaction,
            style: ElevatedButton.styleFrom(
              minimumSize: const Size.fromHeight(50),
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
            ),
            child: const Text('تنفيذ وتحديث المخزون', style: TextStyle(fontSize: 18)),
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _SummaryRow(this.label, this.value, this.color);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [Text(label), Text(value, style: TextStyle(color: color, fontWeight: FontWeight.bold))],
      ),
    );
  }
}

class _ExchangeProductSearch extends HookConsumerWidget {
  final Function(sm.SalesItem) onProductSelected;
  final WidgetRef ref;
  const _ExchangeProductSearch({required this.onProductSelected, required this.ref});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final searchController = useTextEditingController();
    final results = useState<List<sm.ProductModel>>([]);
    final isLoading = useState(false);

    Future<void> onProductData(sm.ProductModel product) async {
      if (product.variants.isNotEmpty) {
        if (context.mounted) {
          final variant = await showDialog<sm.ProductVariant>(
            context: context,
            builder: (ctx) => VariantPickerDialog(product: product),
          );
          if (variant != null) {
            onProductSelected(sm.SalesItem(
              productId: product.id,
              productName: product.name,
              quantity: 1,
              unitPrice: variant.price ?? product.price,
              category: product.category,
              variantColor: variant.color,
              variantSize: variant.size,
            ));
          }
        }
      } else {
        onProductSelected(sm.SalesItem(
          productId: product.id,
          productName: product.name,
          quantity: 1,
          unitPrice: product.price,
          category: product.category,
        ));
      }
      searchController.clear();
      results.value = [];
    }

    void onSearch(String query) async {
      if (query.isEmpty) {
        results.value = [];
        return;
      }
      isLoading.value = true;
      final tenantId = ref.read(tenantIdProvider);
      final allProducts = await ref.read(productRepositoryProvider).getProducts(tenantId);
      
      results.value = allProducts.where((p) => 
        p.name.toLowerCase().contains(query.toLowerCase()) || 
        (p.barcode?.contains(query) ?? false)
      ).take(10).toList();
      
      isLoading.value = false;
    }

    void showScanner() async {
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => const BarcodeScannerDialog(),
      );
      if (result != null && result.isNotEmpty) {
        final tenantId = ref.read(tenantIdProvider);
        final product = await ref.read(productRepositoryProvider).getProductByBarcode(tenantId, result);
        if (product != null) {
          onProductData(product);
        } else {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('لم يتم العثور على المنتج')));
          }
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: searchController,
                onChanged: onSearch,
                decoration: InputDecoration(
                  hintText: 'ابحث بالاسم أو الباركود',
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: showScanner,
              tooltip: 'مسح باركود المادة بالكاميرا',
            ),
          ],
        ),
        if (isLoading.value) const LinearProgressIndicator(),
        if (results.value.isNotEmpty)
          Container(
            height: 150,
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(8)),
            child: ListView.builder(
              itemCount: results.value.length,
              itemBuilder: (context, index) {
                final product = results.value[index];
                return ListTile(
                  dense: true,
                  title: Text(product.name),
                  subtitle: Text('${product.price} IQD'),
                  onTap: () => onProductData(product),
                );
              },
            ),
          ),
      ],
    );
  }
}
