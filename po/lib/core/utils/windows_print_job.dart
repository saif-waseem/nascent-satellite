import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import 'bluetooth_printing_service.dart';

bool get usesWindowsPrinting =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

Future<void> printWindowsDocument({
  required String? printerName,
  required String name,
  required LayoutCallback render,
}) async {
  // Resolve the current default on every job. Never silently redirect a
  // configured queue to another printer (especially a customer invoice).
  final saved = printerName?.trim().toLowerCase() ?? '';
  final printer = (await Printing.listPrinters()).firstWhere(
    (p) => saved.isEmpty
        ? p.isDefault
        : p.name.toLowerCase() == saved || p.url.toLowerCase() == saved,
    orElse: () => throw PrinterFailure(
      saved.isEmpty
          ? 'عيّن طابعة افتراضية في ويندوز أو اختر طابعة في إعدادات الأجهزة.'
          : 'الطابعة «$printerName» غير موجودة. راجع إعدادات الأجهزة.',
    ),
  );
  if (!printer.isAvailable) {
    throw PrinterFailure('الطابعة «${printer.name}» غير متاحة.');
  }
  PrinterFailure? problem;
  Future<Uint8List> layout(PdfPageFormat paper) async {
    try {
      if ([
            paper.marginLeft,
            paper.marginRight,
            paper.marginTop,
            paper.marginBottom,
          ].any((n) => !n.isFinite || n < 0) ||
          !paper.availableWidth.isFinite ||
          !paper.availableHeight.isFinite ||
          paper.availableWidth <= 0 ||
          paper.availableHeight <= 0) {
        throw const PrinterFailure(
          'تحقق من مقاس الورق والهوامش في خصائص طابعة ويندوز.',
        );
      }
      return await render(paper);
    } catch (error) {
      // An exception across the Windows callback can strand the job.
      // Empty bytes abort it before StartPage, then surface the error here.
      problem = error is PrinterFailure
          ? error
          : PrinterFailure(
              'تعذّر تجهيز $name للطباعة. راجع خصائص طابعة ويندوز.',
            );
      return Uint8List(0);
    }
  }

  try {
    final sent = await Printing.directPrintPdf(
      printer: printer,
      name: name,
      onLayout: layout,
      usePrinterSettings: true,
      dynamicLayout: true,
    );
    if (!sent) throw PrinterFailure('تعذّر إرسال $name إلى «${printer.name}».');
  } catch (_) {
    if (problem != null) throw problem!;
    rethrow;
  }
  if (problem != null) throw problem!;
}
