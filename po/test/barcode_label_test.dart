import 'package:shared_models/shared_models.dart';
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

  List<Printer> printers = [
    const Printer(url: 'mock', name: 'Test'),
    const Printer(url: 'desk', name: 'Office', isDefault: true),
  ];
  String? queue;
  int jobs = 0;
  @override
  Future<List<Printer>> listPrinters() async => printers;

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
    expect(printer, isNotNull);
    queue = printer?.url;
    jobs++;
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
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('windows_label_driver_paper', false);
      await repo.saveLabelProtocol(LabelPrinterProtocol.tspl);
      await repo.saveBluetoothLabelSettings(true, 'old');
      driver.paper = PdfPageFormat(40 * mm, 20 * mm);
      await service.printBlankLabelTest(heightMm: 20);
      expect(driver.driverPaper, isTrue);
      expect(driver.queue, 'mock');
      await repo.saveLabelField(LabelField.name, false);
      await repo.saveLabelField(LabelField.price, true);
      await repo.saveLabelField(LabelField.code, false);
      final reopened = PrinterSettingsRepository();
      final fields = await reopened.getSettings();
      expect(
        [fields.labelName, fields.labelPrice, fields.labelCode],
        [false, true, false],
      );
      final fresh = PrintingService(reopened);
      await fresh.printBarcodeLabel(
        name: 'Hidden',
        barcode: '6973560540016',
        price: 1000,
        currency: 'IQD',
      );
      if (output.isNotEmpty)
        await File('$output/fields.pdf').writeAsBytes(driver.bytes);
      await fresh.printAllBarcodeLabels(
        items: [item('6973560540016')],
        currency: 'IQD',
      );
      if (output.isNotEmpty)
        await File('$output/batch.pdf').writeAsBytes(driver.bytes);

      await repo.saveBluetoothSettings(true, 'old');
      final shop = TenantModel(
        id: 'local',
        name: 'متجر اختبار',
        adminIds: [],
        createdAt: DateTime(2026),
      );
      final invoice = SalesInvoiceModel(
        id: 's',
        tenantId: 'local',
        receiptNumber: '12345678',
        items: List.generate(
          36,
          (i) => SalesItem(
            productId: '$i',
            productName: 'كتاب الحساب $i',
            quantity: 1,
            unitPrice: 10000,
          ),
        ),
        totalAmount: 360000,
        date: DateTime(2026),
      );
      driver.paper = PdfPageFormat(58 * mm, 100 * mm, marginAll: 3 * mm);
      await fresh.printSalesInvoice(
        invoice: invoice,
        shopInfo: shop,
        customerBalance: 360000,
      );
      expect(driver.queue, 'desk');
      expect(driver.driverPaper, isTrue);
      expect(
        RegExp(
          r'/Type\s*/Page\b',
        ).allMatches(latin1.decode(driver.bytes)).length,
        greaterThan(1),
      );
      if (output.isNotEmpty)
        await File('$output/receipt.pdf').writeAsBytes(driver.bytes);
      await repo.saveReceiptPrinter('Office');
      driver.paper = PdfPageFormat.a4;
      await fresh.printPurchaseInvoice(
        PurchaseInvoiceModel(
          id: 'p',
          tenantId: 'local',
          supplierId: 'Test',
          items: [],
          totalAmount: 0,
          paidAmount: 0,
          date: DateTime(2026),
        ),
      );
      expect(driver.queue, 'desk');
      if (output.isNotEmpty)
        await File('$output/purchase.pdf').writeAsBytes(driver.bytes);
      await repo.saveLabelPrinter(null);
      driver.paper = PdfPageFormat(50 * mm, 25 * mm);
      await service.printBlankLabelTest();
      expect(driver.queue, 'desk');
      driver.printers = [const Printer(url: 'new', isDefault: true)];
      await service.printBlankLabelTest();
      expect(driver.queue, 'new');
      final count = driver.jobs;
      await expectLater(
        service.printTestPage(isReceipt: true),
        throwsA(isA<PrinterFailure>()),
      );
      driver.printers = [const Printer(url: 'other')];
      await expectLater(
        service.printBlankLabelTest(),
        throwsA(isA<PrinterFailure>()),
      );
      driver.printers = [
        const Printer(url: 'other', isDefault: true, isAvailable: false),
      ];
      await expectLater(
        service.printBlankLabelTest(),
        throwsA(isA<PrinterFailure>()),
      );
      expect(driver.jobs, count);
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
