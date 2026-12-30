import 'dart:math' as math;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'bluetooth_printing_service.dart';

typedef LabelItem = ({String name, String barcode, double price, int count});

class BarcodeLabel {
  BarcodeLabel(double widthMm, double heightMm) {
    if (!widthMm.isFinite ||
        !heightMm.isFinite ||
        widthMm <= 0 ||
        heightMm <= 0) {
      throw const PrinterFailure(
        'حدّد عرض الملصق وارتفاعه بالمليمتر قبل الطباعة.',
      );
    }
    format = PdfPageFormat(
      widthMm * PdfPageFormat.mm,
      heightMm * PdfPageFormat.mm,
      marginAll: 0,
    );
  }

  // The printing plug-in already subtracts the physical origin in Windows.
  // Keep the actual page size and position content inside its printable area.
  BarcodeLabel.fromPrinter(PdfPageFormat paper) {
    double margin(double n) => n.isFinite ? math.max(0.0, n) : double.infinity;
    format = PdfPageFormat(
      paper.width,
      paper.height,
      marginLeft: margin(paper.marginLeft),
      marginRight: margin(paper.marginRight),
      marginTop: margin(paper.marginTop),
      marginBottom: margin(paper.marginBottom),
    );
    if (!format.availableWidth.isFinite ||
        !format.availableHeight.isFinite ||
        format.availableWidth <= 0 ||
        format.availableHeight <= 0) {
      throw const PrinterFailure(
        'تعذّر تحديد مساحة الملصق. تحقق من خصائص الطابعة في ويندوز أو اختر المقاس اليدوي.',
      );
    }
  }

  late final PdfPageFormat format;
  static final symbology = pw.Barcode.code128(
    useCode128A: false,
    useCode128B: true,
    useCode128C: true,
  );

  void validate(LabelItem item) {
    if (item.count < 1 ||
        item.barcode.trim().isEmpty ||
        item.barcode.codeUnits.any((v) => v < 32 || v > 126)) {
      throw PrinterFailure(
        'تحقق من باركود «${item.name}» وعدد النسخ. يتطلب Code 128 حروفاً إنجليزية أو أرقاماً أو رموزاً قابلة للطباعة.',
      );
    }
    if (format.availableHeight < 10 * PdfPageFormat.mm) {
      throw const PrinterFailure(
        'ارتفاع الملصق المتاح أقل من 10 ملم. تحقق من مقاس الورق والهوامش.',
      );
    }
    if (dotsPerModule(item.barcode) < 2) {
      throw PrinterFailure(
        'عرض الملصق لا يكفي لباركود «${item.name}». اختر عرضاً أكبر.',
      );
    }
  }

  static final _ean = pw.Barcode.ean13();
  // Keep Code 128 for internal codes, including leading zeroes. A valid retail
  // EAN can use the shorter native pattern without changing any digits.
  bool _retail(String code) =>
      RegExp(r'^[1-9][0-9]{12}$').hasMatch(code) && _ean.isValid(code);
  pw.Barcode _symbol(String code) => _retail(code) ? _ean : symbology;

  int modules(String code) {
    // Code 128 switches between B and C. Measure the actual narrowest run.
    final runs = _symbol(code).make(code, width: 1, height: 1, drawText: false);
    final unit = runs.map((run) => run.width).reduce(math.min);
    return (1 / unit).round();
  }

  int dotsPerModule(String code) {
    final dots = (format.availableWidth / PdfPageFormat.mm * 8 + 1e-6).floor();
    return dots ~/ (modules(code) + (_retail(code) ? 22 : 20));
  }

  pw.Page page(
    LabelItem item,
    pw.Font font, {
    required bool showName,
    required bool showCode,
    String? price,
  }) {
    final width = format.availableWidth;
    final height = format.availableHeight;
    final bars = modules(item.barcode);
    final barcodeWidth =
        bars * dotsPerModule(item.barcode) * PdfPageFormat.mm / 8;
    final name = showName && item.name.trim().isNotEmpty;
    final textHeight = math.min(17.0, height * (price == null ? 0.24 : 0.18));
    final barHeight =
        height * .92 -
        textHeight *
            ((name ? 1 : 0) + (showCode ? 1 : 0) + (price == null ? 0 : 1));
    pw.Widget caption(String value, {bool rtl = false}) => pw.SizedBox(
      width: width * .92,
      height: textHeight,
      child: pw.FittedBox(
        fit: pw.BoxFit.scaleDown,
        child: pw.Text(
          value,
          textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
          style: pw.TextStyle(
            font: font,
            fontSize: math.min(11.0, textHeight * .69),
          ),
          maxLines: 1,
        ),
      ),
    );
    return pw.Page(
      pageFormat: format,
      build: (_) => pw.Container(
        color: PdfColors.white,
        width: width,
        height: height,
        child: pw.Column(
          mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            if (name) caption(item.name.trim(), rtl: true),
            pw.BarcodeWidget(
              data: item.barcode,
              barcode: _symbol(item.barcode),
              width: barcodeWidth,
              height: barHeight * .94,
              drawText: false,
            ),
            if (showCode) caption(item.barcode),
            if (price != null) caption(price, rtl: true),
          ],
        ),
      ),
    );
  }
}
