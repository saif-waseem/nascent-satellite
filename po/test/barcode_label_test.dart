import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:pos_app/core/utils/barcode_label.dart';
import 'package:pos_app/core/utils/bluetooth_printing_service.dart';
import 'package:pos_app/core/utils/tspl_generator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  LabelItem item(String code) =>
      (name: 'كتاب الحساب', barcode: code, price: 189.0, count: 2);

  test('B-only encoding preserves leading zeroes and lower case', () {
    final bars = BarcodeLabel.symbology.make(
      '001234',
      width: 101,
      height: 12,
      drawText: false,
    );
    expect(bars.last.left + bars.last.width, closeTo(101, .001));
    expect(BarcodeLabel.symbology.isValid('00ab99'), isTrue);
    expect(BarcodeLabel.symbology.isValid('12\n'), isFalse);
  });

  test('invalid data and an unreadable narrow label stop before printing', () {
    expect(() => BarcodeLabel(40, 0), throwsA(isA<PrinterFailure>()));
    for (final code in [
      '',
      '  ',
      '33\nPRINT 1,1',
      'سيف',
      '12345678901234567890123456789',
    ]) {
      expect(
        () => BarcodeLabel(30, 20).validate(item(code)),
        throwsA(isA<PrinterFailure>()),
      );
    }
  });

  test(
    'TSPL uses only a monochrome bitmap, preserving trailing white dots',
    () {
      final buffer = Uint8List(36)
        ..[3] = 255
        ..[35] = 255;
      final job = tsplPage(PdfRaster(9, 1, buffer));
      expect(job, [
        ...ascii.encode('CLS\r\nBITMAP 0,0,2,1,0,'),
        127,
        127,
        ...ascii.encode('\r\nPRINT 1,1\r\n'),
      ]);
    },
  );

  test('ZPL selected on Bluetooth uses a hex graphic instead of ESC/POS', () {
    final page = PdfRaster(1, 1, Uint8List.fromList([0, 0, 0, 255]));
    expect(ascii.decode(zplPage(page)), '^XA^FO0,0^GFA,1,1,1,80^FS^XZ');
  });

  for (final (w, h, code) in [
    (30.0, 20.0, '00123456'),
    (38.1, 25.4, '0012345678901'),
    (50.0, 30.0, 'Ab-0907'),
    (40.0, 30.0, '0012345678901'),
  ]) {
    test('one PDF page per copy with user dimensions $w x $h mm', () async {
      final label = BarcodeLabel(w, h);
      final product = item(code);
      label.validate(product);
      expect(label.format.width / PdfPageFormat.mm, closeTo(w, .0001));
      expect(label.format.height / PdfPageFormat.mm, closeTo(h, .0001));
      expect(label.format.marginLeft, 0);
      final doc = pw.Document();
      final font = pw.Font.ttf(
        await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
      );
      for (var i = 0; i < product.count; i++) {
        doc.addPage(label.page(product, font, showName: true, showCode: true));
      }
      final bytes = await doc.save();
      expect(doc.document.pdfPageList.pages.length, 2);
      const output = String.fromEnvironment('LABEL_FIXTURES');
      if (output.isNotEmpty)
        await File('$output/${w}_$code.pdf').writeAsBytes(bytes);
    });
  }
}
