part of 'sales_management_screen.dart';

class InvoiceTabs extends HookConsumerWidget {
  const InvoiceTabs({super.key, required this.table, required this.toggle});
  final bool table;
  final VoidCallback toggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(salesSessionProvider);
    final manager = ref.read(salesSessionProvider.notifier);
    final controller = useScrollController();
    final colors = Theme.of(context).colorScheme;
    final small = MediaQuery.sizeOf(context).width < 720;
    const extent = 160.0;
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted || !controller.hasClients) return;
        final p = controller.position;
        final start = state.activeIndex * extent;
        final end = start + extent;
        if (start < p.pixels || end > p.pixels + p.viewportDimension) {
          controller.jumpTo(
            (start < p.pixels ? start : end - p.viewportDimension)
                .clamp(0.0, p.maxScrollExtent)
                .toDouble(),
          );
        }
      });
      return null;
    }, [state.activeIndex, state.sessions.length, small]);
    final tabs = SizedBox(
      height: 48,
      child: ListView.builder(
        controller: controller,
        itemExtent: extent,
        scrollDirection: Axis.horizontal,
        itemCount: state.sessions.length,
        itemBuilder: (context, i) {
          final draft = state.sessions[i];
          final active = state.activeIndex == i;
          final title = (draft.sessionName ?? 'وصل ${i + 1}').replaceFirst(
            'وصل ',
            'فاتورة ',
          );
          return Material(
            color: active ? colors.secondaryContainer : colors.surface,
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    selected: active,
                    child: InkWell(
                      onTap: () => manager.setActiveIndex(i),
                      child: Center(
                        child: Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: active
                                ? FontWeight.bold
                                : FontWeight.normal,
                            color: active
                                ? colors.onSecondaryContainer
                                : colors.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'إغلاق $title',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () async {
                    if (draft.items.isNotEmpty ||
                        draft.customerId != null ||
                        draft.discountAmount != 0 ||
                        draft.pointsRedeemed != 0) {
                      final close = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: Text('إغلاق $title؟'),
                          content: const Text(
                            'ستُحذف هذه المسودة فقط، ولن تتأثر الفواتير الأخرى.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('رجوع'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('حذف المسودة'),
                            ),
                          ],
                        ),
                      );
                      if (close != true || !context.mounted) return;
                    }
                    manager.closeById(draft.id);
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        FilledButton.icon(
          onPressed: manager.addSession,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('فاتورة جديدة'),
        ),
        if (MediaQuery.sizeOf(context).width >= 960)
          TextButton.icon(
            onPressed: toggle,
            icon: Icon(table ? Icons.grid_view : Icons.table_rows_outlined),
            label: Text(table ? 'عرض البطاقات' : 'عرض الجدول'),
          ),
      ],
    );
    final warehouse =
        ref.watch(availableWarehousesProvider).value ?? const <String>[];
    final selected = ref.watch(selectedWarehouseProvider);
    final currency = ref.watch(activeBranchCurrencyProvider);
    final settings = PopupMenuButton<String>(
      tooltip: 'تحديد المخزن',
      onSelected: (v) => ref
          .read(selectedWarehouseProvider.notifier)
          .set(v.isEmpty ? null : v),
      itemBuilder: (_) => [
        for (final wh in ['', ...warehouse])
          CheckedPopupMenuItem(
            value: wh,
            checked: (selected ?? '') == wh,
            child: Text(wh.isEmpty ? 'تلقائي' : wh),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.warehouse_outlined, size: 18),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                '${selected ?? "تلقائي"} · $currency',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.expand_more, size: 16),
          ],
        ),
      ),
    );
    if (small) {
      return Column(
        children: [
          Row(
            children: [
              actions,
              Expanded(child: settings),
            ],
          ),
          tabs,
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: tabs),
        actions,
        SizedBox(width: 168, height: 48, child: settings),
      ],
    );
  }
}

class CompactSale extends HookConsumerWidget {
  const CompactSale({
    super.key,
    required this.invoice,
    required this.shiftId,
    required this.chooseCustomer,
  });
  final sm.SalesInvoiceModel invoice;
  final String? shiftId;
  final VoidCallback chooseCustomer;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.read(salesSessionProvider.notifier);
    final money = ref.watch(activeBranchCurrencyProvider);
    final tenant = ref.watch(tenantIdProvider);
    final ratio = ref.watch(tenantProvider).value?.pointsToCurrencyRatio ?? 1.0;
    final net =
        invoice.totalAmount -
        invoice.discountAmount -
        invoice.pointsRedeemed * ratio;
    final customer = invoice.customerId == null
        ? null
        : ref
              .watch(customersListProvider)
              .value
              ?.where((e) => e.id == invoice.customerId)
              .firstOrNull;
    final colors = Theme.of(context).colorScheme;
    final wholesale = useState(false);
    final query = useTextEditingController();
    final qty = useTextEditingController(text: '1');
    final focus = useFocusNode();
    final loading = useState(false);
    final searching = useState(false);
    final footer = _CartFooter(
      activeInvoice: invoice,
      isMobile: false,
      shiftId: shiftId,
    );
    final panel = _POSCartPanel(
      activeInvoice: invoice,
      manager: manager,
      isMobile: false,
      shiftId: shiftId,
    );
    final category = useState<String?>(null);
    final categories = ref.watch(categoriesListProvider).value ?? [];
    final group = categories.where((c) => c.id == category.value).firstOrNull;
    final version = ref.watch(productStockVersionProvider);
    final products = useMemoized(
      () => ref.read(productRepositoryProvider).getProducts(tenant),
      [tenant, version],
    );
    final catalog = useFuture(products, preserveState: false);
    String amount(num n) => n.toStringAsFixed(n % 1 == 0 ? 0 : 2);
    void message(String text) => ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(text)));
    Future<void> add() async {
      if (searching.value || loading.value) return;
      final count = int.tryParse(qty.text);
      if (count == null || count < 1) {
        message('أدخل عدداً صحيحاً أكبر من صفر');
        return;
      }
      searching.value = true;
      try {
        final term = query.text.trim().toLowerCase();
        // The catalog already refreshes on stock notifications. LAN has its own live ledger.
        final all = ref.read(tenantProvider).value?.usesPosLanMaster == true
            ? await ref.read(productRepositoryProvider).getProducts(tenant)
            : await products;
        if (!context.mounted) return;
        final matches = all
            .where(
              (p) =>
                  p.tenantId == tenant &&
                  !p.isArchived &&
                  (group == null ||
                      p.category == group.id ||
                      p.category == group.name) &&
                  (p.name.toLowerCase().contains(term) ||
                      (p.barcode ?? '').toLowerCase().contains(term)),
            )
            .toList();
        final codes = matches
            .where((p) => term.isNotEmpty && p.barcode?.toLowerCase() == term)
            .toList();
        final choices = codes.isNotEmpty ? codes : matches;
        if (choices.isEmpty) {
          message('لا توجد مادة مطابقة في هذا التصنيف');
          return;
        }
        final product = choices.length == 1
            ? choices.first
            : await showDialog<sm.ProductModel>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('اختر المادة'),
                  content: SizedBox(
                    width: 480,
                    height: 360,
                    child: ListView.builder(
                      itemCount: choices.length,
                      itemBuilder: (ctx, i) {
                        final p = choices[i];
                        return ListTile(
                          title: Text(p.name),
                          subtitle: Text(
                            '${p.barcode ?? p.id} · الرصيد ${p.stockQuantity}',
                          ),
                          onTap: () => Navigator.pop(ctx, p),
                        );
                      },
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('رجوع'),
                    ),
                  ],
                ),
              );
        if (!context.mounted ||
            product == null ||
            ref.read(salesSessionProvider).activeInvoice.id != invoice.id) {
          return;
        }
        final success = await addProductWithFefo(
          context: context,
          ref: ref,
          product: product,
          basePrice: wholesale.value
              ? (product.wholesalePrice ?? product.price)
              : product.getPriceForCurrency(money),
          selectedWarehouse: ref.read(selectedWarehouseProvider),
          quantity: count,
        );
        if (success && context.mounted) {
          query.clear();
          qty.text = '1';
          focus.requestFocus();
        }
      } catch (e) {
        if (context.mounted) {
          message('تعذر جلب المادة. حدّث القائمة وحاول مجدداً.');
        }
      } finally {
        if (context.mounted) searching.value = false;
      }
    }

    InputDecoration deco(String title) => InputDecoration(
      labelText: title,
      isDense: true,
      border: const OutlineInputBorder(),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    );
    Widget line(List<Widget> children) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: children),
    );
    Widget label(String text, {bool bold = false}) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal),
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        line([
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('مفرد')),
              ButtonSegment(value: true, label: Text('جملة')),
            ],
            selected: {wholesale.value},
            onSelectionChanged: (v) => wholesale.value = v.first,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: chooseCustomer,
              icon: const Icon(Icons.person_outline),
              label: label(invoice.customerName ?? 'اختيار زبون · نقدي'),
            ),
          ),
          if (invoice.customerId != null)
            IconButton(
              tooltip: 'إزالة الزبون',
              onPressed: () => manager.setCustomer(null, null),
              icon: const Icon(Icons.close),
            ),
        ]),
        line([
          Expanded(
            child: DropdownButtonFormField<String>(
              key: ValueKey(group?.id),
              initialValue: group?.id ?? '',
              isExpanded: true,
              decoration: deco('التصنيف'),
              items: [
                const DropdownMenuItem(value: '', child: Text('كل الأصناف')),
                for (final c in categories)
                  if (c.id.isNotEmpty)
                    DropdownMenuItem(value: c.id, child: label(c.name)),
              ],
              onChanged: (v) => category.value = v,
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 100,
            child: TextField(
              controller: qty,
              keyboardType: TextInputType.number,
              decoration: deco('العدد'),
              onSubmitted: (_) => add(),
            ),
          ),
          if (ref.hasPermission(PosPermission.manageProducts))
            IconButton(
              tooltip: 'تعريف مادة جديدة',
              icon: const Icon(Icons.add_box_outlined),
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ProductFormScreen()),
                );
                if (context.mounted) {
                  ref.read(productStockVersionProvider.notifier).increment();
                }
              },
            ),
        ]),
        line([
          Expanded(
            child: TextField(
              controller: query,
              focusNode: focus,
              autofocus: true,
              decoration: deco('اسم المادة أو الباركود').copyWith(
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: 'مسح الباركود',
                  icon: const Icon(Icons.qr_code_scanner),
                  onPressed: () async {
                    final code = await showDialog<String>(
                      context: context,
                      builder: (_) => const BarcodeScannerDialog(),
                    );
                    if (context.mounted && code != null && code.isNotEmpty) {
                      query.text = code;
                      await add();
                    }
                  },
                ),
              ),
              onSubmitted: (_) => add(),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            onPressed: searching.value ? null : add,
            icon: const Icon(Icons.add),
            label: const Text('إضافة للقائمة'),
          ),
        ]),
        if (catalog.connectionState == ConnectionState.waiting)
          const LinearProgressIndicator(),
        if (catalog.hasError)
          TextButton(
            onPressed: () =>
                ref.read(productStockVersionProvider.notifier).increment(),
            child: const Text('تعذر تحميل المواد · إعادة المحاولة'),
          ),
      ],
    );

    final ready =
        invoice.items.isNotEmpty &&
        net >= 0 &&
        !loading.value &&
        !searching.value;
    final totals = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        line([
          label('المجموع'),
          const SizedBox(width: 8),
          Expanded(
            child: label('${amount(invoice.totalAmount)} $money', bold: true),
          ),
          TextButton(
            onPressed: () => footer._showDiscountDialog(context, ref),
            child: Text('الخصم  ${amount(invoice.discountAmount)}'),
          ),
          if (invoice.customerId != null)
            TextButton(
              onPressed: () =>
                  footer._showLoyaltyDialog(context, ref, invoice.customerId!),
              child: Text('نقاط  ${invoice.pointsRedeemed}'),
            ),
        ]),
        line([
          label('بعد الخصم'),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${amount(net)} $money',
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
                color: colors.primary,
              ),
            ),
          ),
          if (customer != null)
            Flexible(child: label('الدين السابق  ${amount(customer.balance)}')),
        ]),
        line([
          Expanded(child: label('الواصل  ${amount(net)}')),
          label('المتبقي  0'),
        ]),
        line([
          Expanded(
            child: FilledButton.icon(
              onPressed: ready
                  ? () => footer._handleCheckout(
                      context,
                      ref,
                      forcePrint: false,
                      loading: loading,
                      shiftId: shiftId,
                    )
                  : null,
              icon: const Icon(Icons.save_outlined),
              label: Text(loading.value ? 'جارٍ الحفظ' : 'حفظ فقط'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: ready
                  ? () => footer._handleCheckout(
                      context,
                      ref,
                      forcePrint: true,
                      loading: loading,
                      shiftId: shiftId,
                    )
                  : null,
              icon: const Icon(Icons.print_outlined),
              label: const Text('حفظ وطباعة'),
            ),
          ),
        ]),
      ],
    );
    Widget row([int? index]) {
      final item = index == null ? null : invoice.items[index];
      return Container(
        height: item == null ? 40 : 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        color: item == null
            ? colors.secondaryContainer
            : index!.isEven
            ? colors.surface
            : colors.surfaceContainerLow,
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: label(
                item == null
                    ? 'اسم المادة'
                    : [item.productName, item.variantColor, item.variantSize]
                          .whereType<String>()
                          .where((s) => s != 'Default')
                          .join(' · '),
                bold: true,
              ),
            ),
            Expanded(
              flex: 2,
              child: label(item == null ? 'السعر' : amount(item.unitPrice)),
            ),
            Expanded(
              flex: 2,
              child: item == null
                  ? label('العدد')
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: () => panel._showQuantityDialog(
                          context,
                          manager,
                          index!,
                          item,
                        ),
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        label: Text('${item.quantity}'),
                      ),
                    ),
            ),
            Expanded(
              flex: 2,
              child: item == null
                  ? label('الخصم')
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: () => panel._showItemDiscountDialog(
                          context,
                          ref,
                          manager,
                          index!,
                          item,
                        ),
                        child: Text(amount(item.discount)),
                      ),
                    ),
            ),
            Expanded(
              flex: 2,
              child: label(
                item == null ? 'الإجمالي' : amount(item.totalPrice),
                bold: true,
              ),
            ),
            SizedBox(
              width: 48,
              child: item == null
                  ? label('حذف')
                  : IconButton(
                      tooltip: 'حذف ${item.productName}',
                      icon: Icon(Icons.delete_outline, color: colors.error),
                      onPressed: () => panel._removeLine(ref, index!, item),
                    ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * .64),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: controls),
                    const SizedBox(width: 24),
                    Expanded(child: totals),
                  ],
                ),
              ),
            ),
          ),
          row(),
          Expanded(
            child: invoice.items.isEmpty
                ? const Center(
                    child: Text('امسح الباركود أو ابحث بالاسم لإضافة أول مادة'),
                  )
                : ListView.builder(
                    itemCount: invoice.items.length,
                    itemBuilder: (_, i) => row(i),
                  ),
          ),
        ],
      ),
    );
  }
}
