import 'package:flutter/foundation.dart';
import 'package:printing/src/interface.dart' show PrintingPlatform;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pos_app/features/common/data/printer_settings_repository.dart';
import 'package:pos_app/core/utils/printing_service.dart';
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

class _Driver extends PrintingPlatform {
  bool? driverPaper;
  late Uint8List bytes;
  late PdfPageFormat paper;

  @override
  Future<List<Printer>> listPrinters() async => [
    const Printer(url: 'mock', name: 'Test'),
  ];

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
    bool windowsModernDialog,
  ) async {
    expect(printer?.url, 'mock');
    driverPaper = usePrinterSettings;
    expect(dynamicLayout, usePrinterSettings);
    bytes = await onLayout(paper);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  LabelItem item(String code) =>
      (name: 'كتاب الحساب', barcode: code, price: 189.0, count: 2);

  test(
    'Windows respects fresh paper size and hard margins for every job',
    () async {
      SharedPreferences.setMockInitialValues({});
      final repo = PrinterSettingsRepository();
      await repo.saveLabelPrinter('mock');
      await repo.saveCustomDimensions(width: 40, height: 30);
      final driver = _Driver();
      final original = PrintingPlatform.instance;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      PrintingPlatform.instance = driver;
      addTearDown(() {
        PrintingPlatform.instance = original;
        debugDefaultTargetPlatformOverride = null;
      });
      const mm = PdfPageFormat.mm;
      final service = PrintingService(repo);
      const output = String.fromEnvironment('LABEL_FIXTURES');
      for (final width in [40.0, 50.0, 32.0]) {
        driver.paper = PdfPageFormat(
          width * mm,
          width / 2 * mm,
          marginLeft: 1.5 * mm,
          marginRight: .5 * mm,
          marginTop: .5 * mm,
          marginBottom: 1 * mm,
        );
        await service.printAllBarcodeLabels(
          items: [
            (
              name: 'دارو طفل',
              barcode: '6973560540016',
              price: 1000.0,
              count: 3,
            ),
          ],
          currency: 'IQD',
          showPrice: true,
        );
        expect(driver.driverPaper, isTrue);
        expect(
          RegExp(
            r'/Type\s*/Page\b',
          ).allMatches(latin1.decode(driver.bytes)).length,
          3,
        );
        if (output.isNotEmpty)
          await File('$output/driver_$width.pdf').writeAsBytes(driver.bytes);
      }
      driver.paper = const PdfPageFormat(30, 20, marginAll: 20);
      await expectLater(
        service.printBlankLabelTest(),
        throwsA(isA<PrinterFailure>()),
      );
      expect(driver.bytes, isEmpty);
      await repo.saveWindowsLabelPaper(false);
      await service.printBlankLabelTest(heightMm: 20);
      expect(driver.driverPaper, isFalse);
      if (output.isNotEmpty)
        await File('$output/manual.pdf').writeAsBytes(driver.bytes);
      expect(
        PrinterSettings(useBluetoothForLabels: true).canUseDriverPaper,
        isFalse,
      );
      expect(
        PrinterSettings(
          labelProtocol: LabelPrinterProtocol.tspl,
        ).canUseDriverPaper,
        isFalse,
      );
    },
  );

  test('invalid margins fail and valid symbols keep their original value', () {
    expect(
      () => BarcodeLabel.fromPrinter(
        const PdfPageFormat(100, 100, marginAll: 51),
      ),
      throwsA(isA<PrinterFailure>()),
    );
    final label = BarcodeLabel(40, 20);
    expect(label.modules('6973560540016'), 95);
    expect(label.modules('6973560540017'), isNot(95));
    expect(label.dotsPerModule('6973560540016'), greaterThanOrEqualTo(2));
    expect(label.modules('0012345678901'), lessThan(11 * 13 + 35));
  });

  test('Adaptive encoding preserves leading zeroes and lower case', () {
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
