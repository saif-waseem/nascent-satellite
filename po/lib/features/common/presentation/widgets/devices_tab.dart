import '../../../../core/utils/windows_print_job.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:printing/printing.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import '../../../../core/utils/bluetooth_printing_service.dart';
import '../../data/printer_settings_repository.dart';
import '../../data/app_settings_repository.dart';
import '../../../../core/utils/printing_service.dart';

class DevicesTab extends HookConsumerWidget {
  const DevicesTab({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final printerSettingsAsync = ref.watch(printerSettingsProvider);
    final appSettingsAsync = ref.watch(appSettingsProvider);

    return printerSettingsAsync.when(
      data: (settings) => appSettingsAsync.when(
        data: (appSettings) => _buildContent(context, ref, settings, appSettings),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
      ),
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(child: Text('Error: $err')),
    );
  }

  Widget _buildContent(BuildContext context, WidgetRef ref, PrinterSettings pSettings, AppSettings aSettings) {
    final windows = usesWindowsPrinting;
    // Local controllers to prevent rebuild flickering during typing
    final widthController = useTextEditingController(text: pSettings.customWidth.toString());
    final heightController = useTextEditingController(text: pSettings.customHeight.toString());
    final marginController = useTextEditingController(text: pSettings.customMargin.toString());

    // Sync controllers if settings change externally
    useEffect(() {
      if (double.tryParse(widthController.text) != pSettings.customWidth) {
        widthController.text = pSettings.customWidth.toString();
      }
      if (double.tryParse(heightController.text) != pSettings.customHeight) {
        heightController.text = pSettings.customHeight.toString();
      }
      if (double.tryParse(marginController.text) != pSettings.customMargin) {
        marginController.text = pSettings.customMargin.toString();
      }
      return null;
    }, [pSettings.customWidth, pSettings.customHeight, pSettings.customMargin]);

    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('إعدادات الطابعات والأجهزة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            if (windows) const Text('يُستخدم مقاس الورق والهوامش من خصائص كل طابعة في ويندوز. عند عدم الاختيار تُستخدم الطابعة الافتراضية.'),
            const SizedBox(height: 24),

            // --- Receipt Printer Section ---
            _buildPrinterSection(
              context,
              ref,
              isReceipt: true,
              title: 'طابعة الفواتير',
              subtitle: 'تستخدم لطباعة وصولات البيع والمشتريات',
              printerName: pSettings.receiptPrinterId,
              onSelect: (name) => ref.read(printerSettingsRepositoryProvider).saveReceiptPrinter(name),
              onAutoDetect: () => _autoDetectPreset(ref, pSettings.receiptPrinterId, isReceipt: true),
            ),

            const SizedBox(height: 16),

            // --- Barcode Printer Section ---
            _buildPrinterSection(
              context,
              ref,
              title: 'طابعة الباركود',
              isReceipt: false,
              subtitle: 'تستخدم لطباعة ملصقات الباركود للمواد',
              printerName: pSettings.labelPrinterId,
              onSelect: (name) => ref.read(printerSettingsRepositoryProvider).saveLabelPrinter(name),
              onAutoDetect: () => _autoDetectPreset(ref, pSettings.labelPrinterId, isReceipt: false),
            ),

            const SizedBox(height: 16),

            const Text('محتوى ملصق الباركود', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const Text('يُحفظ الاختيار على هذا الجهاز للطباعة الفردية والمجمّعة.'),
            for (final (field, title, enabled) in [
              (LabelField.name, 'اسم المنتج', pSettings.labelName),
              (LabelField.price, 'السعر', pSettings.labelPrice),
              (LabelField.code, 'الرقم أسفل الباركود', pSettings.labelCode),
            ])
              SwitchListTile(
                title: Text(title), value: enabled,
                onChanged: (value) async {
                  try {
                    await ref.read(printerSettingsRepositoryProvider).saveLabelField(field, value);
                  } catch (_) {
                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('تعذّر حفظ محتوى الملصق.')));
                  } finally {
                    if (context.mounted) ref.invalidate(printerSettingsProvider);
                  }
                },
              ),
            if (!windows) ...[
            _buildBluetoothSection(
              context,
              ref,
              title: 'طابعة باركود بلوتوث (اختياري)',
              subtitle: 'استخدم طابعة بلوتوث مخصصة للملصقات',
              isEnabled: pSettings.useBluetoothForLabels,
              isLabel: true,
              macAddress: pSettings.bluetoothLabelPrinterMac,
              onToggle: (val) => val ? _pickBluetoothPrinter(context, ref, isLabel: true) : ref.read(printerSettingsRepositoryProvider).saveBluetoothLabelSettings(false, pSettings.bluetoothLabelPrinterMac),
              onSearch: () => _pickBluetoothPrinter(context, ref, isLabel: true),
            ),

            const SizedBox(height: 16),

            // --- Receipt Bluetooth Section ---
            _buildBluetoothSection(
              context,
              ref,
              title: 'طابعة وصلات بلوتوث (للجوال)',
              subtitle: 'تطبع مباشرة عبر البلوتوث للطابعات الحرارية',
              isEnabled: pSettings.useBluetooth,
              isLabel: false,
              macAddress: pSettings.bluetoothPrinterMac,
              onToggle: (val) => val ? _pickBluetoothPrinter(context, ref, isLabel: false) : ref.read(printerSettingsRepositoryProvider).saveBluetoothSettings(false, pSettings.bluetoothPrinterMac),
              onSearch: () => _pickBluetoothPrinter(context, ref, isLabel: false),
            ),

            const SizedBox(height: 32),
            const Text('قياسات الورق (Paper Presets)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),

            // --- Receipt Presets ---
            const Text('حجم ورق الوصلات:', style: TextStyle(fontSize: 14, color: Colors.grey)),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildPresetCard(
                    title: 'Standard (Large)',
                    subtitle: '80mm Thermal',
                    isSelected: pSettings.receiptPreset == ReceiptPreset.thermal80,
                    onTap: () => _updateReceiptPreset(ref, ReceiptPreset.thermal80),
                    icon: Icons.receipt_long,
                  ),
                  const SizedBox(width: 12),
                  _buildPresetCard(
                    title: 'Small (Compact)',
                    subtitle: '58mm Thermal',
                    isSelected: pSettings.receiptPreset == ReceiptPreset.thermal58,
                    onTap: () => _updateReceiptPreset(ref, ReceiptPreset.thermal58),
                    icon: Icons.receipt,
                  ),
                  const SizedBox(width: 12),
                  _buildPresetCard(
                    title: 'Office A4',
                    subtitle: 'Standard Paper',
                    isSelected: pSettings.receiptPreset == ReceiptPreset.a4,
                    onTap: () => _updateReceiptPreset(ref, ReceiptPreset.a4),
                    icon: Icons.description,
                  ),
                  const SizedBox(width: 12),
                  _buildPresetCard(
                    title: 'Custom',
                    subtitle: 'مخصص',
                    isSelected: pSettings.receiptPreset == ReceiptPreset.custom,
                    onTap: () => _updateReceiptPreset(ref, ReceiptPreset.custom),
                    icon: Icons.settings_overscan,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // --- Label Printer Protocol ---
            const Text('بروتوكول طابعة الباركود:', style: TextStyle(fontSize: 14, color: Colors.grey)),
            const SizedBox(height: 8),
            Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: Colors.blue.withOpacity(0.3))),
              color: Colors.blue.withOpacity(0.02),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<LabelPrinterProtocol>(
                      isExpanded: true,
                      value: pSettings.labelProtocol,
                      decoration: const InputDecoration(border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
                      items: const [
                        DropdownMenuItem(value: LabelPrinterProtocol.auto, child: Text('تلقائي (Auto)')),
                        DropdownMenuItem(value: LabelPrinterProtocol.tspl, child: Text('TSPL (Xprinter/TSC/GP)')),
                        DropdownMenuItem(value: LabelPrinterProtocol.zpl, child: Text('ZPL (Zebra)')),
                        DropdownMenuItem(value: LabelPrinterProtocol.pdf, child: Text('PDF (عام - عبر الويندوز)')),
                      ],
                      onChanged: (val) async {
                        if (val != null) {
                          await ref.read(printerSettingsRepositoryProvider).saveLabelProtocol(val);
                          ref.invalidate(printerSettingsProvider);
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    const Text('للبلوتوث اختر تلقائي لطابعة ESC/POS أو اختر TSPL أو ZPL حسب الطابعة.', style: TextStyle(color: Colors.grey, fontSize: 12)),
                  ],
                ),
              ),
            ),

              const SizedBox(height: 32),
              const Text('إعدادات القياس والأبعاد (بالمليمتر)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.blue)),
              const SizedBox(height: 16),
              Row(
                children: [
                   Expanded(
                    child: TextField(
                      controller: widthController,
                      decoration: const InputDecoration(labelText: 'العرض (mm)', border: OutlineInputBorder()),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: heightController,
                      decoration: const InputDecoration(labelText: 'الارتفاع (mm)', border: OutlineInputBorder(), hintText: 'أكبر من صفر للملصقات'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: marginController,
                      decoration: const InputDecoration(labelText: 'الحاشية (mm)', border: OutlineInputBorder()),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                icon: const Icon(Icons.check_circle_outline),
                label: const Text('حفظ الأبعاد المخصصة'),
                onPressed: () async {
                  double? parse(String text) => double.tryParse(text.trim().replaceAll(',', '.').replaceAll('٫', '.'));
                  final w = parse(widthController.text);
                  final h = parse(heightController.text);
                  final m = parse(marginController.text);
                  if (w == null || h == null || m == null || !w.isFinite || !h.isFinite || !m.isFinite ||
                      w <= 0 || h < 0 || m < 0) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تحقق من الأبعاد بالمليمتر.')));
                    return;
                  }
                  await ref.read(printerSettingsRepositoryProvider).saveCustomDimensions(
                    width: w,
                    height: h,
                    margin: m,
                  );
                  ref.invalidate(printerSettingsProvider);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم حفظ الأبعاد بنجاح')));
                  }
                },
              ),
            ],

            const SizedBox(height: 32),
            const Divider(),
            const SizedBox(height: 24),

            // --- Hardware Features ---
            const Text('ميزات إضافية', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            Card(
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Colors.grey.withOpacity(0.2))),
              child: Column(
                children: [
                  if (!windows) ...[
                  SwitchListTile(
                    title: const Text('الطباعة التلقائية (Auto Print)'),
                    subtitle: const Text('إرسال الفاتورة للطابعة فور إنهاء البيع'),
                    value: aSettings.autoPrintReceipt,
                    onChanged: (val) async {
                      final newSettings = aSettings.copyWith(autoPrintReceipt: val);
                      await ref.read(appSettingsRepositoryProvider).saveSettings(newSettings);
                      ref.invalidate(appSettingsProvider);
                    },
                  ),
                  const Divider(height: 1),
                  ],
                  SwitchListTile(
                    title: const Text('فتح درج الكاشير (Cash Drawer)'),
                    subtitle: const Text('إرسال أمر الفتح عبر طابعة الوصلات (ESC/POS)'),
                    value: aSettings.openCashDrawer,
                    onChanged: (val) async {
                      final newSettings = aSettings.copyWith(openCashDrawer: val);
                      await ref.read(appSettingsRepositoryProvider).saveSettings(newSettings);
                      ref.invalidate(appSettingsProvider);
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPresetCard({
    required String title,
    required String subtitle,
    required bool isSelected,
    required VoidCallback onTap,
    required IconData icon,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 160,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isSelected ? Colors.blue.withOpacity(0.05) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? Colors.blue : Colors.grey.withOpacity(0.2),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          children: [
            Icon(icon, color: isSelected ? Colors.blue : Colors.grey, size: 32),
            const SizedBox(height: 12),
            Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: isSelected ? Colors.blue : Colors.black)),
            Text(subtitle, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
          ],
        ),
      ),
    );
  }

  Widget _buildBluetoothSection(
    BuildContext context, 
    WidgetRef ref, {
    required String title,
    required String subtitle,
    required bool isEnabled,
    required bool isLabel,
    required String? macAddress,
    required Function(bool) onToggle,
    required VoidCallback onSearch,
  }) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Colors.blue.withOpacity(0.3))),
      color: Colors.blue.withOpacity(0.02),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    Text(subtitle, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                  ],
                )),
                Switch(
                  value: isEnabled,
                  onChanged: (val) async {
                    await onToggle(val);
                    if (!context.mounted) return;
                    ref.invalidate(printerSettingsProvider);
                  },
                ),
              ],
            ),
            if (isEnabled) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  const Icon(Icons.bluetooth, color: Colors.blue),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('الطابعة المحفوظة', style: TextStyle(fontSize: 12, color: Colors.grey)),
                        Text(macAddress ?? 'لم يتم اختيار طابعة بلوتوث', 
                          style: TextStyle(
                            fontWeight: FontWeight.bold, 
                            color: macAddress == null ? Colors.red : null
                          )
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.print_outlined),
                    tooltip: 'طباعة اختبار عبر البلوتوث',
                    onPressed: () => showPrintFailure(context, ref.read(printingServiceProvider).printTestPage(isReceipt: !isLabel)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.search, size: 18),
                    tooltip: 'بحث بالبلوتوث',
                    onPressed: onSearch,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPrinterSection(
    BuildContext context, 
    WidgetRef ref, {
    required String title,
    required String subtitle,
    required String? printerName,
    required bool isReceipt,
    required Future<void> Function(String?) onSelect,
    required VoidCallback onAutoDetect,
  }) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Colors.grey.withOpacity(0.2))),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    Text(subtitle, style: TextStyle(color: Colors.grey[600], fontSize: 12)),
                  ],
                )),
                if (!usesWindowsPrinting && printerName != null)
                  TextButton.icon(
                    onPressed: onAutoDetect,
                    icon: const Icon(Icons.auto_fix_high, size: 16),
                    label: const Text('التعرف التلقائي'),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 8,
              children: [
                const Icon(Icons.print, color: Colors.blue),
                const SizedBox(width: 12),
                SizedBox(
                  width: 155,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('الطابعة المختارة:', style: TextStyle(fontSize: 12, color: Colors.grey)),
                      Text(printerName ?? (usesWindowsPrinting ? 'طابعة ويندوز الافتراضية' : 'لم يتم الاختيار بعد'),
                        style: TextStyle(
                          fontWeight: FontWeight.bold, 
                          color: printerName == null ? null : Colors.green
                        )
                      ),
                    ],
                  ),
                ),
                if (usesWindowsPrinting || printerName != null) ...[
                  if (usesWindowsPrinting && !isReceipt)
                    IconButton(
                      tooltip: 'اختبار ثلاثة ملصقات بمقاس ويندوز',
                      icon: const Icon(Icons.view_agenda_outlined),
                      onPressed: () => showPrintFailure(context,
                        ref.read(printingServiceProvider).printBlankLabelTest()),
                    )
                  else if (!isReceipt) ...[
                    HookBuilder(
                      builder: (context) {
                        final testHeightController = useTextEditingController(text: '30');
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // حقل النص الصغير لتحديد الارتفاع بالمليمتر
                            SizedBox(
                              width: 100, // عرض مناسب ومحجوز للحقل الصغير
                              child: TextField(
                                controller: testHeightController,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(
                                  labelText: "ارتفاع الاختبار (mm)",
                                  border: OutlineInputBorder(),
                                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),

                            // الزر الحالي الخاص بك بعد التعديل ليستدعي المعامل الجديد
                            ElevatedButton(
                              onPressed: () async {
                                // استخراج القيمة أو اعتماد 30 كقيمة افتراضية عند الفشل
                                final double targetHeight = double.tryParse(testHeightController.text) ?? 30.0;

                                await showPrintFailure(context, ref.read(printingServiceProvider).printBlankLabelTest(heightMm: targetHeight));
                              },
                              child: const Text("اختبار الطباعة"),
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(width: 4),
                  ],
                  IconButton(
                    icon: const Icon(Icons.print_outlined, color: Colors.blue),
                    tooltip: 'طباعة صفحة تجريبية',
                    onPressed: () => showPrintFailure(context, ref.read(printingServiceProvider).printTestPage(isReceipt: isReceipt)),
                  ),
                  const SizedBox(width: 4),
                ],
                ElevatedButton.icon(
                  icon: const Icon(Icons.search, size: 18),
                  label: const Text('بحث'),
                  onPressed: () => _pickPrinter(context, ref, onSelect, isReceipt: isReceipt),
                ),
                if (printerName != null) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: usesWindowsPrinting ? 'استخدام طابعة ويندوز الافتراضية' : 'إلغاء الاختيار',
                    icon: const Icon(Icons.clear, color: Colors.red),
                    onPressed: () async {
                      try {
                        await onSelect(null);
                      } catch (_) {
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذّر حفظ الطابعة.')));
                      }
                      if (!context.mounted) return;
                      ref.invalidate(printerSettingsProvider);
                    },
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _updateReceiptPreset(WidgetRef ref, ReceiptPreset preset) async {
    await ref.read(printerSettingsRepositoryProvider).saveReceiptPreset(preset);
    // Also sync the old paperType for backward compatibility
    if (preset == ReceiptPreset.a4) {
      await ref.read(printerSettingsRepositoryProvider).savePaperType(PaperType.a4);
    } else {
      await ref.read(printerSettingsRepositoryProvider).savePaperType(PaperType.thermal80mm);
    }
    ref.invalidate(printerSettingsProvider);
  }

  Future<void> _updateLabelPreset(WidgetRef ref, LabelPreset preset) async {
    await ref.read(printerSettingsRepositoryProvider).saveLabelPreset(preset);
    ref.invalidate(printerSettingsProvider);
  }

  Future<void> _autoDetectPreset(WidgetRef ref, String? printerId, {required bool isReceipt}) async {
    if (printerId == null) return;

    final idLower = printerId.toLowerCase();

    if (isReceipt) {
      if (idLower.contains('58') || idLower.contains('zjiang') || idLower.contains('pos-58') || idLower.contains('bill')) {
        await _updateReceiptPreset(ref, ReceiptPreset.thermal58);
      } else if (idLower.contains('a4') || idLower.contains('laser') || idLower.contains('l3110') || idLower.contains('hp') || idLower.contains('canon') || idLower.contains('brother')) {
        await _updateReceiptPreset(ref, ReceiptPreset.a4);
      } else if (idLower.contains('xp') || idLower.contains('receipt') || idLower.contains('thermal') || idLower.contains('printer')) {
        await _updateReceiptPreset(ref, ReceiptPreset.thermal80);
      } else {
        // Default to A4 if it seems like an office printer, else 80mm
        if (idLower.contains('inkjet') || idLower.contains('copy')) {
           await _updateReceiptPreset(ref, ReceiptPreset.a4);
        } else {
           await _updateReceiptPreset(ref, ReceiptPreset.thermal80);
        }
      }
    } else {
      if (idLower.contains('standard') || idLower.contains('40x30') || idLower.contains('label')) {
        await _updateLabelPreset(ref, LabelPreset.standard4030);
      } else if (idLower.contains('jewelry') || idLower.contains('30x20') || idLower.contains('ring')) {
        await _updateLabelPreset(ref, LabelPreset.jewelry3020);
      } else if (idLower.contains('shipping') || idLower.contains('100x150') || idLower.contains('zpl') || idLower.contains('zebra') || idLower.contains('dymo')) {
        await _updateLabelPreset(ref, LabelPreset.shipping100150);
      } else {
        await _updateLabelPreset(ref, LabelPreset.standard4030);
      }
    }
  }

  Future<void> _pickPrinter(BuildContext context, WidgetRef ref, Future<void> Function(String?) onSelect, {required bool isReceipt}) async {
    final printers = await Printing.listPrinters();

    if (!context.mounted) return;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('اختر الطابعة من القائمة'),
        content: SizedBox(
          width: double.maxFinite,
          child: printers.isEmpty 
            ? const Text('لم يتم العثور على طابعات معرفة في الويندوز')
            : ListView.builder(
                shrinkWrap: true,
                itemCount: printers.length,
                itemBuilder: (context, index) {
                  final printer = printers[index];
                  return ListTile(
                    leading: const Icon(Icons.print),
                    title: Text(printer.name),
                    subtitle: Text(printer.url),
                    onTap: () async {
                      // Save the printer identifier
                      try {
                          await onSelect(printer.name);
                        } catch (_) {
                          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذّر حفظ الطابعة.')));
                          return;
                        }
                        if (!context.mounted) return;
                      ref.invalidate(printerSettingsProvider);

                      // Auto detect type based on name if possible
                      if (context.mounted) {
                        if (!usesWindowsPrinting) _autoDetectPreset(ref, printer.name, isReceipt: isReceipt);
                        Navigator.pop(context);
                      }
                    },
                  );
                },
              ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('إغلاق')),
        ],
      ),
    );
  }

  Future<void> _pickBluetoothPrinter(BuildContext context, WidgetRef ref, {required bool isLabel}) async {
    // Bluetooth selection is mainly for mobile. On Windows, system printers are preferred.
    if (Theme.of(context).platform == TargetPlatform.windows) {
       ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('إعدادات البلوتوث متاحة فقط في نسخة الجوال. يرجى استخدام طابعات النظام في نسخة الحاسوب.')));
       return;
    }

    try {
      final devices = await bluetoothPrinterProvider.getPairedDevices();
      if (!context.mounted) return;
      final device = await showDialog<BluetoothInfo>(
        context: context,
        builder: (dialog) => SimpleDialog(
          title: const Text('اختر طابعة بلوتوث'),
          children: [
            for (final d in devices)
              ListTile(
                leading: const Icon(Icons.bluetooth),
                title: Text(d.name),
                subtitle: Text(d.macAdress),
                onTap: () => Navigator.pop(dialog, d),
              ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('إذا لم تجد الطابعة، أقرنها من إعدادات الهاتف أولاً.'),
            ),
          ],
        ),
      );
      if (device == null || !context.mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      final waiting = messenger.showSnackBar(const SnackBar(content: Text('جارٍ اختبار الاتصال بالطابعة…')));
      try {
        await bluetoothPrinterProvider.probe(device.macAdress);
      } finally {
        waiting.close();
      }
      if (!context.mounted) return;
      final repo = ref.read(printerSettingsRepositoryProvider);
      if (isLabel) {
        await repo.saveBluetoothLabelSettings(true, device.macAdress);
      } else {
        await repo.saveBluetoothSettings(true, device.macAdress);
      }
      if (!context.mounted) return;
      ref.invalidate(printerSettingsProvider);
      messenger.showSnackBar(const SnackBar(content: Text('نجح اختبار الاتصال. سيُعاد الاتصال عند كل طباعة.')));
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e is PrinterFailure ? e.message : 'تعذّر اختيار الطابعة. تأكد من الإقران والصلاحيات.'),
        ));
      }
    }
  }
}
