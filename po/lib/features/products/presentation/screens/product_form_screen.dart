import 'package:uuid/uuid.dart';
import 'package:shared_models/src/widgets/product_entry_options.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:intl/intl.dart';
import '../../data/product_repository.dart';
import '../../../../core/providers/tenant_provider.dart';
import '../providers/category_provider.dart';
import '../../../../core/services/storage_service.dart';
import '../providers/product_settings_provider.dart';
import '../../../reports/data/audit_repository.dart';
import '../../../../core/providers/permissions_provider.dart';
import '../../presentation/providers/product_providers.dart';
import 'dart:async';
import '../../../../core/widgets/smart_image.dart';
import '../../../../core/widgets/barcode_scanner_dialog.dart';
import 'package:flutter/foundation.dart';


import 'category_management_screen.dart';
part 'compact_product.dart';

class ProductFormScreen extends HookConsumerWidget {
  final ProductModel? product;
  const ProductFormScreen({super.key, this.product});

  InputDecoration _inputDecoration(String label, {Widget? suffixIcon, String? errorText, String? hintText}) {
    return InputDecoration(
      labelText: label,
      hintText: hintText,
      errorText: errorText,
      filled: true,
      fillColor: Colors.grey.shade50,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.blue.shade400, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      suffixIcon: suffixIcon,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isEditing = product != null;
    final tenantId = ref.watch(tenantIdProvider);
    final prefs=ref.read(sharedPreferencesProvider);
    final layoutKey='product.compact.$tenantId';
    final compact=useState(prefs.getBool(layoutKey)??false);
    final archivalEnabled = ref.watch(productArchivalEnabledProvider);

    final nameController = useTextEditingController(text: product?.name ?? '');
    final barcodeController = useTextEditingController(text: product?.barcode ?? '');
    final purchasePriceController = useTextEditingController(text: product?.purchasePrice?.toString() ?? '');
    final retailPriceController = useTextEditingController(text: product?.price.toString() ?? '');
    
    
    final wholesalePriceController = useTextEditingController(text: product?.wholesalePrice?.toString() ?? '');
    final stockController = useTextEditingController(text: product?.stockQuantity.toString() ?? '0');
    final productCurrency = useState<String>(product?.unit ?? 'د.ع');
    final minStockController = useTextEditingController(text: product?.minStockLevel?.toString() ?? '5');
    final unitController = useTextEditingController(text: product?.unit ?? 'قطعة');
    final categoryController = useTextEditingController(text: product?.category ?? 'عام');
    final descriptionController = useTextEditingController(text: product?.description ?? '');
    
    final expiryDate = useState<DateTime?>(product?.expiryDate);
    final images = useState<List<String>>(product?.images ?? []);
    final supplierId = useState<String?>(product?.lastSupplierId);


    final variants = useState<List<ProductVariant>>(product?.variants ?? []);
    
    final advanced = useState(false);
    final colors = useState(entryValues([...?product?.colors, ...?product?.variants.map((v)=>v.color)]));
    final sizes = useState(entryValues([...?product?.sizes, ...?product?.variants.map((v)=>v.size)]));
    final useColors = useState(colors.value.isNotEmpty);
    final useSizes = useState(sizes.value.isNotEmpty);

    void changeOption(bool isColor, List<String> next) => changeEntryOption(
        context, isColor, next, colors:colors, sizes:sizes, variants:variants,
        useColors:useColors.value,useSizes:useSizes.value,baseStock:int.tryParse(stockController.text)??0);
    final isOffer = useState(product?.isOffer ?? false);
    final isFeaturedDeal = useState(product?.isFeaturedDeal ?? false);
    final isDailyStarred = useState(product?.isDailyStarred ?? false);

    final categoriesAsync = ref.watch(categoriesListProvider);

    final isCheckingBarcode = useState(false);
    final existingProductWithBarcode = useState<ProductModel?>(null);
    final debounceTimer = useRef<Timer?>(null);

    void _checkBarcode(String barcode) {
      debounceTimer.value?.cancel();
      existingProductWithBarcode.value=null;
      isCheckingBarcode.value=false;
      if (barcode.isEmpty || (isEditing && barcode == product?.barcode)) {
        existingProductWithBarcode.value = null;
        return;
      }

      debounceTimer.value?.cancel();
      debounceTimer.value = Timer(const Duration(milliseconds: 600), () async {
        isCheckingBarcode.value = true;
        try {
          final repo = ref.read(productRepositoryProvider);
          final match = await repo.getProductByBarcode(tenantId, barcode);
          if (!context.mounted || barcodeController.text!=barcode) return;
          if (match != null && match.id != product?.id) {
            existingProductWithBarcode.value = match;
          } else {
            existingProductWithBarcode.value = null;
          }
        } catch (_) {
          if (context.mounted && barcodeController.text==barcode) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('تعذر فحص الباركود')));
          }
        } finally {
          if (context.mounted && barcodeController.text==barcode) isCheckingBarcode.value = false;
        }
      });
    }

    useEffect(() {
      barcodeController.addListener(() => _checkBarcode(barcodeController.text));
      return () => debounceTimer.value?.cancel();
    }, [barcodeController]);

    void _handleDelete() async {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(archivalEnabled ? 'نقل للأرشيف؟' : 'حذف نهائي؟'),
          content: Text(archivalEnabled 
            ? 'هل تريد نقل هذا المنتج للأرشيف؟ يمكنك استعادته لاحقاً.' 
            : 'سيتم حذف هذا المنتج نهائياً من السيرفر. لا يمكن التراجع!'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: Text(archivalEnabled ? 'نقل للأرشيف' : 'حذف نهائي'),
            ),
          ],
        ),
      );

      if (confirmed == true && isEditing) {
        final repo = ref.read(productRepositoryProvider);
        await repo.deleteProduct(tenantId, product!.id, permanent: !archivalEnabled);
        
        final staff = ref.read(currentStaffProvider);
        ref.read(auditRepositoryProvider).log(
          tenantId: tenantId,
          staffId: staff?.id ?? 'system',
          staffName: staff?.name ?? 'System',
          action: archivalEnabled ? 'archive_product' : 'delete_product',
          description: '${archivalEnabled ? "أرشفة" : "حذف"} المنتج: ${product!.name}',
          metadata: {'productId': product!.id},
        );

        ref.invalidate(pagedGeneralProductsProvider);
        ref.invalidate(productCountProvider);

        if (context.mounted) {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(archivalEnabled ? 'تم النقل للأرشيف' : 'تم الحذف نهائياً')));
        }
      }
    }

    final isLoading = useState(false);

    void _handleSave() async {
      if (isLoading.value) return;
      if (compact.value) {
        final prices = [purchasePriceController, retailPriceController, wholesalePriceController];
        final quantities = [if(variants.value.isEmpty) stockController, minStockController];
        if(prices.any((field) {
          final text=field.text.trim();
          final value=double.tryParse(text);
          return text.isNotEmpty && (value==null||!value.isFinite||value<0);
        }) || quantities.any((field)=>field.text.trim().isNotEmpty && (int.tryParse(field.text.trim())??-1)<0)){
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('راجع الأسعار والكميات. يجب أن تكون الكمية عدداً صحيحاً غير سالب.')));
          return;
        }
      }
      if (nameController.text.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('يرجى إدخال اسم المنتج')));
        return;
      }

      late List<ProductVariant> savedVariants;
      try {
        savedVariants = entryVariants(variants.value, useColors.value, useSizes.value);
      } on FormatException catch (error) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
        return;
      }
      final totalStock = savedVariants.isEmpty ? int.tryParse(stockController.text) ?? 0
          : savedVariants.fold<int>(0,(sum,v)=>sum+v.stock);
      final draftProduct = (product ?? ProductModel(
        id: const Uuid().v4(), tenantId: tenantId, name: '', category: '', description: '', price: 0.0,
      )).copyWith(
        name: nameController.text.trim(),
        description: descriptionController.text.trim(),
        barcode: barcodeController.text.trim(),
        purchasePrice: double.tryParse(purchasePriceController.text) ?? 0.0,
        price: double.tryParse(retailPriceController.text) ?? 0.0,
        
        
        wholesalePrice: double.tryParse(wholesalePriceController.text) ?? 0.0,
        stockQuantity: totalStock,
        minStockLevel: int.tryParse(minStockController.text) ?? 0,
        unit: unitController.text.trim(),
        category: categoryController.text.trim(),
        expiryDate: expiryDate.value,
        images: images.value,


        sizes: useSizes.value ? entryValues([...sizes.value,...savedVariants.map((v)=>v.size)]) : [],
        colors: useColors.value ? entryValues([...colors.value,...savedVariants.map((v)=>v.color)]) : [],
        variants: savedVariants,
        isOffer: isOffer.value,
        isFeaturedDeal: isFeaturedDeal.value,
        isDailyStarred: isDailyStarred.value,
        lastSupplierId: supplierId.value,
        isArchived: false,
      );
      final newProduct = draftProduct.copyWith(
        expiryDate: BatchInventoryHelper.earliestValidExpiry(draftProduct) ?? expiryDate.value,
      );

      try {
        isLoading.value = true;
        final repo = ref.read(productRepositoryProvider);
        await repo.saveProduct(tenantId, newProduct);
        if (!context.mounted) return;
        final waiting = ref.read(tenantProvider).value?.isPosCloudAllowed == true &&
            repo.pendingProducts(tenantId).contains(newProduct.id);
        
        final staff = ref.read(currentStaffProvider);
        ref.read(auditRepositoryProvider).log(
          tenantId: tenantId,
          staffId: staff?.id ?? 'system',
          staffName: staff?.name ?? 'System',
          action: isEditing ? 'edit_product' : 'add_product',
          description: '${isEditing ? "تعديل" : "إضافة"} منتج: ${newProduct.name}',
          metadata: {'productId': newProduct.id},
        );

        ref.invalidate(pagedGeneralProductsProvider);
        ref.invalidate(productCountProvider);

        if (context.mounted) {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(waiting ? 'حُفظ على هذا الجهاز، والمزامنة معلّقة' : 'تم الحفظ بنجاح')));
        }
      } catch (e) {
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('خطأ: $e')));
      } finally {
        if(context.mounted)isLoading.value = false;
      }
    }

    if(compact.value){
      final colorsOf=Theme.of(context).colorScheme;
      return Scaffold(appBar:AppBar(title:Text(isEditing?'تعديل مادة':'تعريف مادة جديدة'),
        actions:[TextButton.icon(onPressed:(){compact.value=false;prefs.setBool(layoutKey,false);},
          icon:const Icon(Icons.view_agenda_outlined),label:const Text('العرض العادي'))]),
        body:SafeArea(child:Column(children:[
          Expanded(child:SingleChildScrollView(padding:const EdgeInsets.all(16),child:Center(child:ConstrainedBox(
            constraints:const BoxConstraints(maxWidth:1000),
            child:CompactProductFields(
              name:nameController,barcode:barcodeController,category:categoryController,categories:categoriesAsync.value?.map((c)=>c.name).toList()??[],
              cost:purchasePriceController,price:retailPriceController,wholesale:wholesalePriceController,unit:unitController,
              stock:stockController,minimum:minStockController,description:descriptionController,originalId:product?.id,
              quantityFromVariants:variants.value.isEmpty?null:variants.value.fold<int>(0,(n,v)=>n+v.stock),
              checking:isCheckingBarcode.value,duplicate:existingProductWithBarcode.value?.name,
              scan:()async{final result=await showDialog<String>(context:context,builder:(_)=>const BarcodeScannerDialog());
                if(context.mounted&&result!=null&&result.isNotEmpty)barcodeController.text=result;},
              manageCategories:()async{await Navigator.push(context,MaterialPageRoute(builder:(_)=>const CategoryManagementScreen()));
                if(context.mounted)ref.invalidate(categoriesProvider);},
              expiry:expiryDate.value,pickExpiry:()async{
                final date=await showDatePicker(context:context,initialDate:expiryDate.value??DateTime.now(),
                  firstDate:DateTime(1900),lastDate:DateTime(2200));
                if(context.mounted&&date!=null)expiryDate.value=date;
              },
              extra:Column(children:[
                ProductOptionValues(label:'الأصناف / الألوان',values:colors.value,enabled:useColors.value,
                  onToggle:(v)=>useColors.value=v,onChange:(v)=>changeOption(true,v)),
                ProductOptionValues(label:'الأحجام',values:sizes.value,enabled:useSizes.value,
                  onToggle:(v)=>useSizes.value=v,onChange:(v)=>changeOption(false,v)),
                TextButton.icon(icon:const Icon(Icons.add),label:const Text('إضافة صف للمخزون'),
                  onPressed:()=>_showAddVariantDialog(context,variants,useColors.value,useSizes.value,colors,sizes)),
                EntryInventoryTable(variants:variants.value,onEdit:(i)=>editEntryLocations(context,variants,i),
                  onPrice:(i)=>editVariantPrice(context,variants,i),onRemove:(i)=>variants.value=List.of(variants.value)..removeAt(i)),
                _buildImageGrid(images,tenantId,ref),_buildAdvancedOptions(isOffer,isFeaturedDeal,isDailyStarred)
              ])))))),
          Material(color:colorsOf.surfaceContainerLow,child:Padding(padding:const EdgeInsets.all(12),child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
            TextButton(onPressed:()=>Navigator.pop(context),child:const Text('إلغاء')),
            const SizedBox(width:16),FilledButton.icon(icon:const Icon(Icons.save_outlined),onPressed:isLoading.value?null:_handleSave,
              label:Text(isLoading.value?'جارٍ الحفظ':'حفظ المادة'))])))
        ])));
    }
    return Scaffold(
      backgroundColor: Colors.grey.shade100,
      appBar: AppBar(
        backgroundColor: const Color(0xff428345), foregroundColor: Colors.white,
        title: Text(isEditing ? 'تعديل: ${product?.name}' : 'منتج جديد'),
        centerTitle: true,
        actions: [
          TextButton.icon(style:TextButton.styleFrom(foregroundColor:Colors.white),
            onPressed:(){compact.value=true;prefs.setBool(layoutKey,true);},icon:const Icon(Icons.view_compact_outlined),label:const Text('مضغوط')),
          if (isEditing)
             IconButton(
               icon: const Icon(Icons.delete_forever, color: Colors.red),
               onPressed: _handleDelete,
               tooltip: archivalEnabled ? 'أرشفة' : 'حذف نهائي',
             ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isMobile = constraints.maxWidth < 650;
          final isTablet = constraints.maxWidth >= 650 && constraints.maxWidth < 1024;
          
          return Center(
            child: Container(
              constraints: BoxConstraints(maxWidth: isMobile ? double.infinity : 950),
              margin: isMobile ? EdgeInsets.zero : EdgeInsets.symmetric(
                vertical: isTablet ? 12 : 24, 
                horizontal: isTablet ? 8 : 16
              ),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: isMobile ? BorderRadius.zero : BorderRadius.circular(20),
                boxShadow: isMobile ? [] : [
                  BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 15, offset: const Offset(0, 5))
                ],
              ),
              child: ClipRRect(
                borderRadius: isMobile ? BorderRadius.zero : BorderRadius.circular(20),
                child: Material(type: MaterialType.transparency, child: Column(
                  children: [
                    if (!isMobile) Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border(bottom: BorderSide(color: Colors.grey.shade100)),
                      ),
                      child: Row(
                        children: [
                          if (isMobile) 
                            IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
                          const Spacer(),
                          _windowControl(Icons.remove, Colors.grey, () => Navigator.pop(context)),
                          const SizedBox(width: 12),
                          _windowControl(Icons.crop_square, Colors.grey, () {}),
                          const SizedBox(width: 12),
                          _windowControl(Icons.close, Colors.red, () => Navigator.pop(context)),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.all(isMobile ? 16 : 32),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ProductEntryMode(advanced: advanced.value, onChanged: (v)=>advanced.value=v),
                        const SizedBox(height:16),
                        _buildSectionHeader('المعلومات الأساسية', Icons.info_outline),
                            const SizedBox(height: 16),
                        TextField(
                          controller: nameController,
                          decoration: _inputDecoration('اسم المنتج'),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  TextField(
                                    controller: barcodeController,
                                    decoration: _inputDecoration(
                                      'الباركود', 
                                      suffixIcon: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (isCheckingBarcode.value)
                                            const Padding(
                                              padding: EdgeInsets.all(8.0),
                                              child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                                            ),
                                          IconButton(
                                            icon: const Icon(Icons.refresh, color: Colors.blue),
                                            tooltip: 'توليد عشوائي',
                                            onPressed: () => barcodeController.text = DateTime.now().millisecondsSinceEpoch.toString(),
                                          ),
                                          IconButton(
                                            icon: const Icon(Icons.qr_code_scanner, color: Colors.green),
                                            tooltip: 'مسح بالكاميرا',
                                            onPressed: () async {
                                              final result = await showDialog<String>(
                                                context: context,
                                                builder: (ctx) => const BarcodeScannerDialog(),
                                              );
                                              if (result != null && result.isNotEmpty) {
                                                barcodeController.text = result;
                                              }
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        TextField(controller: descriptionController, decoration: _inputDecoration('وصف المنتج'), maxLines: 2),
                        ProductOptionValues(label:'الأصناف / الألوان',values:colors.value,enabled:useColors.value,
                          onToggle:(v)=>useColors.value=v,onChange:(v)=>changeOption(true,v)),
                        ProductOptionValues(label:'الأحجام',values:sizes.value,enabled:useSizes.value,
                          onToggle:(v)=>useSizes.value=v,onChange:(v)=>changeOption(false,v)),
                        const SizedBox(height:16),
                        if(!advanced.value) ...[
                          const SizedBox(height: 16),
                          _buildSectionHeader('الأسعار والمخزون الأولي', Icons.price_change_outlined),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: purchasePriceController,
                                  decoration: _inputDecoration('سعر الشراء (التكلفة)'),
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: TextField(
                                  controller: retailPriceController,
                                  decoration: _inputDecoration('سعر البيع'),
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: stockController,
                                  decoration: _inputDecoration('الكمية الأولية (المخزون)'),
                                  keyboardType: TextInputType.number,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: TextField(
                                  controller: minStockController,
                                  decoration: _inputDecoration('حد التنبيه (النواقص)'),
                                  keyboardType: TextInputType.number,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: ['د.ع', '\$', 'ر.س', 'د.إ', 'د.ك', 'ج.م', '€', '£', 'TL', 'ر.ق', 'ر.ع', 'د.ب', 'د.أ'].contains(productCurrency.value)
                                ? productCurrency.value
                                : 'د.ع',
                            decoration: _inputDecoration('عملة تسعير المنتج'),
                            items: const [
                              DropdownMenuItem(value: 'د.ع', child: Text('د.ع - دينار عراقي')),
                              DropdownMenuItem(value: '\$', child: Text('\$ - دولار أمريكي')),
                              DropdownMenuItem(value: 'ر.س', child: Text('ر.س - ريال سعودي')),
                              DropdownMenuItem(value: 'د.إ', child: Text('د.إ - درهم إماراتي')),
                              DropdownMenuItem(value: 'د.ك', child: Text('د.ك - دينار كويتي')),
                              DropdownMenuItem(value: 'ج.م', child: Text('ج.م - جنيه مصري')),
                              DropdownMenuItem(value: '€', child: Text('€ - يورو أوروبي')),
                              DropdownMenuItem(value: '£', child: Text('£ - جنيه إسترليني')),
                              DropdownMenuItem(value: 'TL', child: Text('TL - ليرة تركية')),
                              DropdownMenuItem(value: 'ر.ق', child: Text('ر.ق - ريال قطري')),
                              DropdownMenuItem(value: 'ر.ع', child: Text('ر.ع - ريال عماني')),
                              DropdownMenuItem(value: 'د.ب', child: Text('د.ب - دينار بحريني')),
                              DropdownMenuItem(value: 'د.أ', child: Text('د.أ - دينار أردني')),
                            ],
                            onChanged: (val) {
                              if (val != null) {
                                productCurrency.value = val;
                                unitController.text = val;
                              }
                            },
                          ),
                        ],
                        if(advanced.value)...[
                        _buildSectionHeader('المخزون والأسعار', Icons.inventory_2_outlined),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                initialValue: variants.value.isEmpty ? null : variants.value.fold<int>(0,(n,v)=>n+entryStock(v)).toString(),
                                controller: variants.value.isEmpty ? stockController : null,
                                key: ValueKey((variants.value.isEmpty, variants.value.fold<int>(0,(n,v)=>n+entryStock(v)))),
                                decoration: _inputDecoration('الكمية الإجمالية'),
                                keyboardType: TextInputType.number,
                                readOnly: variants.value.isNotEmpty,
                                style: variants.value.length > 1 ? const TextStyle(color: Colors.grey) : null,
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: TextField(
                                controller: minStockController,
                                decoration: _inputDecoration('حد التنبيه (النواقص)'),
                                keyboardType: TextInputType.number,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        if (isMobile) ...[
                          Row(
                            children: [
                              Expanded(child: TextField(controller: purchasePriceController, decoration: _inputDecoration('سعر الشراء'), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                              const SizedBox(width: 16),
                              Expanded(child: TextField(controller: retailPriceController, decoration: _inputDecoration('سعر البيع'), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(child: TextField(controller: wholesalePriceController, decoration: _inputDecoration('سعر الجملة'), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                            ],
                          ),
                        ] else ...[
                          Row(
                            children: [
                              Expanded(child: TextField(controller: purchasePriceController, decoration: _inputDecoration('سعر الشراء'), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                              const SizedBox(width: 16),
                              Expanded(child: TextField(controller: retailPriceController, decoration: _inputDecoration('سعر البيع'), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                              const SizedBox(width: 16),
                              Expanded(child: TextField(controller: wholesalePriceController, decoration: _inputDecoration('سعر الجملة'), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                            ],
                          ),
                        ],
                        const SizedBox(height: 32),
                        Wrap(children:[TextButton.icon(icon:const Icon(Icons.add),label:const Text('إضافة صف للمخزون'),
                          onPressed:() => _showAddVariantDialog(context,variants,useColors.value,useSizes.value,colors,sizes))]),
                        EntryInventoryTable(variants:variants.value,onEdit:(i)=>editEntryLocations(context,variants,i),
                          onPrice:(i)=>editVariantPrice(context,variants,i),onRemove:(i)=>variants.value=List.of(variants.value)..removeAt(i)),
                        ],
                        const SizedBox(height: 32),
                        _buildSectionHeader('تصنيفات وصور', Icons.category_outlined),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: Consumer(builder: (context, ref, _) {
                                final cats = ref.watch(categoriesListProvider).value ?? [];
                                return Autocomplete<String>(
                                  optionsBuilder: (val) => cats.map((c) => c.name).where((s) => s.contains(val.text)),
                                  onSelected: (s) => categoryController.text = s,
                                  fieldViewBuilder: (ctx, ctrl, focus, onFieldSubmitted) {
                                    if (ctrl.text.isEmpty && categoryController.text.isNotEmpty) ctrl.text = categoryController.text;
                                    return TextField(
                                      controller: ctrl,
                                      focusNode: focus,
                                      onChanged: (v) => categoryController.text = v,
                                      decoration: _inputDecoration('القسم / Category'),
                                    );
                                  },
                                );
                              }),
                            ),
                            const SizedBox(width: 16),
                            Expanded(child: TextField(controller: unitController, decoration: _inputDecoration('الوحدة (قطعة، درزن...)'))),
                          ],
                        ),
                        const SizedBox(height: 16),

                        const SizedBox(height: 24),
                        const Text('صور المنتج:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                        const SizedBox(height: 12),
                        _buildImageGrid(images, tenantId, ref),
                        const SizedBox(height: 32),
                        _buildSectionHeader('خيارات إضافية', Icons.settings_outlined),
                        _buildAdvancedOptions(isOffer, isFeaturedDeal, isDailyStarred),
                      ],
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Colors.grey.shade200))),
                  child: Wrap( alignment: WrapAlignment.end, children: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
                      const SizedBox(width: 16),
                      ElevatedButton(
                        onPressed: _handleSave,
                        style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 15), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                        child: Text(isLoading.value ? 'جاري الحفظ...' : 'حفظ المنتج'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ));
    },
  ),
);
}

  void _showAddVariantDialog(BuildContext context, ValueNotifier<List<ProductVariant>> variants, bool useColors, bool useSizes, ValueNotifier<List<String>> colors, ValueNotifier<List<String>> sizes) {
    showAddWarehouseRowDialog(
      context,
      variants: variants,
      useColors: useColors,
      useSizes: useSizes,
      colors: colors,
      sizes: sizes,
    );
  }

  Widget _buildAdvancedOptions(
    ValueNotifier<bool> isOffer, 
    ValueNotifier<bool> isFeaturedDeal, 
    ValueNotifier<bool> isDailyStarred,
  ) {
    return Column(
      children: [
        SwitchListTile(
          title: const Text('تمييز كعرض (Special Offer)'),
          subtitle: const Text('سيظهر المنتج في قسم العروض'),
          value: isOffer.value,
          onChanged: (v) => isOffer.value = v,
          secondary: Icon(Icons.local_offer, color: Colors.orange.shade400),
        ),
        SwitchListTile(
          title: const Text('منتج مميز (Featured Deal)'),
          subtitle: const Text('سيظهر في الشريط العلوي المميز'),
          value: isFeaturedDeal.value,
          onChanged: (v) => isFeaturedDeal.value = v,
          secondary: Icon(Icons.star, color: Colors.yellow.shade700),
        ),
        SwitchListTile(
          title: const Text('منتج يومي (Daily Starred)'),
          subtitle: const Text('تفعيل ميزة النجوم اليومية'),
          value: isDailyStarred.value,
          onChanged: (v) => isDailyStarred.value = v,
          secondary: Icon(Icons.calendar_today, color: Colors.purple.shade400),
        ),
      ],
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, color: Colors.blue.shade700, size: 20),
        const SizedBox(width: 8),
        Flexible(child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.black87))),
      ],
    );
  }

  Widget _buildImageGrid(ValueNotifier<List<String>> images, String tenantId, WidgetRef ref) {
    return SizedBox(
      height: 100,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: images.value.length + 1,
        itemBuilder: (ctx, i) {
          if (i == images.value.length) {
            return InkWell(
              onTap: () async {
                final url = await ref.read(storageServiceProvider).pickAndUploadImage(tenantId: tenantId, folder: 'products');
                if (url != null) images.value = [...images.value, url];
              },
              child: Container(
                width: 100,
                decoration: BoxDecoration(color: Colors.blue.shade50, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.blue.shade100)),
                child: Icon(Icons.add_a_photo, color: Colors.blue.shade600),
              ),
            );
          }
          return Container(
            width: 100,
            margin: const EdgeInsets.only(right: 12),
            child: Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SmartImage(
                    imageUrl: images.value[i],
                    width: 100,
                    height: 100,
                    fit: BoxFit.cover,
                  ),
                ),
                Align(
                  alignment: Alignment.topRight,
                  child: IconButton(
                    icon: const Icon(Icons.remove_circle, color: Colors.red),
                    onPressed: () => images.value = List.from(images.value)..removeAt(i),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _windowControl(IconData icon, Color color, VoidCallback onTap) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Icon(icon, color: color.withOpacity(0.8), size: 20),
      ),
    );
  }
}
