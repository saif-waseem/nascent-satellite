part of 'product_form_screen.dart';

class CompactProductFields extends StatelessWidget {
  const CompactProductFields({
    super.key,
    required this.name,
    required this.barcode,
    required this.category,
    required this.categories,
    required this.cost,
    required this.price,
    required this.wholesale,
    required this.unit,
    required this.stock,
    required this.minimum,
    required this.description,
    required this.expiry,
    required this.pickExpiry,
    required this.originalId,
    required this.quantityFromVariants,
    required this.checking,
    required this.duplicate,
    required this.scan,
    required this.manageCategories,
    required this.extra,
  });
  final TextEditingController name,
      barcode,
      category,
      cost,
      price,
      wholesale,
      stock,
      minimum,
      unit,
      description;
  final List<String> categories;
  final DateTime? expiry;
  final String? originalId, duplicate;
  final int? quantityFromVariants;
  final bool checking;
  final VoidCallback pickExpiry, scan, manageCategories;
  final Widget extra;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;
    Widget field(
      String text,
      TextEditingController controller, {
      bool number = false,
      Widget? suffix,
      String? hint,
    }) {
      return TextField(
        controller: controller,
        keyboardType: number
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          labelText: text,
          isDense: true,
          contentPadding: const EdgeInsets.all(12),
          border: const OutlineInputBorder(),
          hintText: hint,
          suffixIcon: suffix,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= 750 ? 2 : 1;
        final width = (box.maxWidth - 16 * (columns - 1)) / columns;
        final actions = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (checking)
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            IconButton(
              tooltip: 'توليد باركود',
              icon: const Icon(Icons.autorenew),
              onPressed: () => barcode.text = DateTime.now()
                  .millisecondsSinceEpoch
                  .toString(),
            ),
            IconButton(
              tooltip: 'مسح بالكاميرا',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: scan,
            ),
          ],
        );
        final fields = [
          field('اسم المادة', name),
          field('الباركود', barcode, suffix: actions),
          field(
            'تصنيف المادة',
            category,
            suffix: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                PopupMenuButton<String>(
                  tooltip: 'قائمة التصنيفات',
                  enabled: categories.isNotEmpty,
                  onSelected: (v) => category.text = v,
                  itemBuilder: (_) => [
                    for (final item in categories)
                      PopupMenuItem(value: item, child: Text(item)),
                  ],
                  icon: const Icon(Icons.expand_more),
                ),
                IconButton(
                  tooltip: 'إضافة وإدارة التصنيفات',
                  onPressed: manageCategories,
                  icon: const Icon(Icons.add_box_outlined),
                ),
              ],
            ),
          ),
          field('وحدة القياس', unit),
          field('تكلفة القطعة', cost, number: true),
          field('سعر البيع · مفرد', price, number: true),
          field('سعر البيع · جملة', wholesale, number: true),
          if (quantityFromVariants == null)
            field(
              originalId == null ? 'الرصيد الافتتاحي' : 'الكمية',
              stock,
              number: true,
            )
          else
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'الرصيد من الأصناف والأحجام',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              child: Text('$quantityFromVariants'),
            ),
          field('حد التنبيه', minimum, number: true),
          OutlinedButton.icon(
            onPressed: pickExpiry,
            icon: const Icon(Icons.event_outlined),
            label: Text(
              expiry == null
                  ? 'تحديد تاريخ الصلاحية'
                  : 'انتهاء الصلاحية  ${DateFormat("dd-MM-yyyy").format(expiry!)}',
            ),
          ),
          field('الوصف والملاحظات', description),
          InputDecorator(
            decoration: const InputDecoration(
              labelText: 'معرّف المادة',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            child: SelectableText(
              originalId ?? 'يتولّد عند الحفظ',
              maxLines: 1,
            ),
          ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (duplicate != null)
              Text(
                'الباركود مستخدم في $duplicate',
                style: TextStyle(color: color.error),
              ),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                for (final item in fields)
                  SizedBox(width: width, height: 50, child: item),
              ],
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              maintainState: true,
              title: const Text('الأصناف والأحجام والصور وخيارات المخزون'),
              children: [extra],
            ),
          ],
        );
      },
    );
  }
}
