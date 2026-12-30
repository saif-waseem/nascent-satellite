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

  late final PdfPageFormat format;
  static final symbology = pw.Barcode.code128(
    useCode128A: false,
    useCode128B: true,
    useCode128C: false,
  );

  void validate(LabelItem item) {
    if (item.count < 1 ||
        item.barcode.trim().isEmpty ||
        item.barcode.codeUnits.any((v) => v < 32 || v > 126)) {
      throw PrinterFailure(
        'تحقق من باركود «${item.name}» وعدد النسخ. يتطلب Code 128 B حروفاً إنجليزية أو أرقاماً أو رموزاً قابلة للطباعة.',
      );
    }
    // Code 128 B: start, data, checksum, stop, and 10 quiet modules per side.
    if (format.width / PdfPageFormat.mm * 8 < modules(item.barcode) + 20) {
      throw PrinterFailure(
        'عرض الملصق لا يكفي لباركود «${item.name}». اختر عرضاً أكبر.',
      );
    }
  }

  int modules(String code) => 11 * code.length + 35;

  pw.Page page(
    LabelItem item,
    pw.Font font, {
    required bool showName,
    required bool showCode,
    String? price,
  }) {
    final width = format.width;
    final height = format.height;
    final bars = modules(item.barcode);
    final barcodeWidth = width * bars / (bars + 20);
    final name = showName && item.name.trim().isNotEmpty;
    final textHeight = height * (price == null ? 0.26 : 0.20);
    final barHeight =
        height -
        textHeight *
            ((name ? 1 : 0) + (showCode ? 1 : 0) + (price == null ? 0 : 1));
    pw.Widget caption(String value, {bool rtl = false}) => pw.SizedBox(
      width: width * .96,
      height: textHeight,
      child: pw.FittedBox(
        fit: pw.BoxFit.scaleDown,
        child: pw.Text(
          value,
          textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
          style: pw.TextStyle(
            font: font,
            fontSize: math.min(11.0, textHeight * .65),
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
              barcode: symbology,
              width: barcodeWidth,
              height: barHeight * .84,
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
