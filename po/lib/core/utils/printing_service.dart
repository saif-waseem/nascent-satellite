import 'dart:typed_data' show BytesBuilder;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:windows_printer/windows_printer.dart';
import '../../features/common/data/printer_settings_repository.dart';
import '../../features/reports/data/report_repository.dart';
import 'package:intl/intl.dart';
import 'bluetooth_printing_service.dart';
import 'tspl_generator.dart';
import 'barcode_label.dart';


class PrintingService {
  final PrinterSettingsRepository _repo;
  static pw.Font? _cachedArabicFont;

  PrintingService(this._repo);

  Future<pw.Font> _loadArabicFont({bool forceUpdate = false}) async {
    if (_cachedArabicFont != null && !forceUpdate) return _cachedArabicFont!;

    // 1. Try loading from local assets (Offline-first)
    try {
      final fontData = await rootBundle.load('assets/fonts/Cairo-Regular.ttf');
      _cachedArabicFont = pw.Font.ttf(fontData);
      return _cachedArabicFont!;
    } catch (e) {
      debugPrint('Loading Cairo from assets failed: $e. Falling back to Google Fonts.');
    }

    // 2. Fallback to Google Fonts (Online)
    try {
      _cachedArabicFont = await PdfGoogleFonts.cairoRegular();
      return _cachedArabicFont!;
    } catch (e) {
      debugPrint('Google Fonts Cairo failed: $e');
    }

    try {
      _cachedArabicFont = await PdfGoogleFonts.amiriRegular();
      return _cachedArabicFont!;
    } catch (e) {
      debugPrint('Google Fonts Amiri failed: $e');
    }

    _cachedArabicFont = pw.Font.helvetica();
    return _cachedArabicFont!;
  }

  pw.ThemeData _createTheme(pw.Font font) {
    return pw.ThemeData.withFont(
      base: font,
      bold: font,
      italic: font,
      boldItalic: font,
    );
  }

  Future<void> printSalesInvoice({
    required SalesInvoiceModel invoice,
    required TenantModel shopInfo,
    bool useDirectPrint = false,
    double? customerBalance,
  }) async {
    final settings = await _repo.getSettings();
    final arabicFont = await _loadArabicFont();
    final displayCurrency = (invoice.currency != null && invoice.currency!.trim().isNotEmpty)
        ? invoice.currency!
        : shopInfo.currencyUnit;
    
    PdfPageFormat pageFormat;
    bool isA4 = false;
    
    if (settings.receiptPreset == ReceiptPreset.custom) {
      final w = settings.customWidth > 0 ? settings.customWidth : 80.0;
      final h = settings.customHeight > 0 ? settings.customHeight : 500.0; 
      final m = settings.customMargin;
      
      pageFormat = PdfPageFormat(
        w * PdfPageFormat.mm,
        h * PdfPageFormat.mm,
        marginAll: m * PdfPageFormat.mm,
      );
      isA4 = w > 150;
    } else {
      switch (settings.receiptPreset) {
        case ReceiptPreset.a4:
          pageFormat = PdfPageFormat.a4;
          isA4 = true;
          break;
        case ReceiptPreset.thermal58:
          pageFormat = PdfPageFormat.roll57;
          break;
        case ReceiptPreset.thermal80:
        default:
          pageFormat = PdfPageFormat.roll80;
          break;
      }
    }

    pw.ImageProvider? logoImage;
    if (shopInfo.logoUrl != null && shopInfo.logoUrl!.isNotEmpty) {
      try {
        logoImage = await networkImage(shopInfo.logoUrl!);
      } catch (_) {}
    }

    final pdf = pw.Document();

    pdf.addPage(
      pw.Page(
        pageFormat: pageFormat,
        theme: _createTheme(arabicFont),
        build: (pw.Context context) {
          return pw.Directionality(
            textDirection: pw.TextDirection.rtl,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Center(
                  child: pw.Column(
                    children: [
                      if (logoImage != null) ...[
                        pw.Container(height: isA4 ? 80 : 60, child: pw.Image(logoImage)),
                        pw.SizedBox(height: 8),
                      ],
                      pw.Text(shopInfo.name, style: pw.TextStyle(fontSize: isA4 ? 22 : 18, fontWeight: pw.FontWeight.bold)),
                      if (shopInfo.description.isNotEmpty) pw.Text(shopInfo.description, style: pw.TextStyle(fontSize: isA4 ? 12 : 10)),
                      pw.Text('هاتف: ${shopInfo.whatsappNumber}', style: pw.TextStyle(fontSize: isA4 ? 12 : 10)),
                    ],
                  ),
                ),
                pw.SizedBox(height: 10),
                pw.Divider(),
                pw.Center(
                  child: pw.Column(
                    children: [
                      if (invoice.isReturned) ...[
                        pw.Container(
                          padding: const pw.EdgeInsets.all(4),
                          decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.red, width: 2)),
                          child: pw.Text('إرجاع / RETURN', style: pw.TextStyle(fontSize: 18, color: PdfColors.red, fontWeight: pw.FontWeight.bold)),
                        ),
                        pw.SizedBox(height: 10),
                      ],
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.center,
                        children: [
                          pw.Column(
                            children: [
                              pw.SizedBox(height: isA4 ? 40 : 20),
                              pw.Text('RECEIPT', style: pw.TextStyle(fontSize: isA4 ? 16 : 14, fontWeight: pw.FontWeight.bold)),
                            ],
                          ),
                          pw.SizedBox(width: 20),
                          pw.Column(
                            children: [
                              pw.BarcodeWidget(
                                barcode: pw.Barcode.code128(),
                                data: invoice.receiptNumber,
                                width: isA4 ? 120 : 100,
                                height: isA4 ? 30 : 25,
                              ),
                              pw.SizedBox(height: 4),
                              pw.Text(invoice.receiptNumber, style: pw.TextStyle(fontSize: isA4 ? 10 : 8, fontWeight: pw.FontWeight.bold)),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                pw.Divider(thickness: 1),
                pw.SizedBox(height: 10),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('التاريخ والوقت: ${invoice.date.toString().substring(0, 16)}', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                    if (invoice.customerName != null) pw.Text('الزبون: ${invoice.customerName}', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                  ],
                ),
                pw.SizedBox(height: 12),
                pw.Table(
                  border: pw.TableBorder.all(width: 0.5, color: PdfColors.grey400),
                  columnWidths: const {
                    0: pw.FlexColumnWidth(3),
                    1: pw.FlexColumnWidth(1),
                    2: pw.FlexColumnWidth(2),
                    3: pw.FlexColumnWidth(2),
                  },
                  children: [
                    pw.TableRow(
                      decoration: const pw.BoxDecoration(border: pw.TableBorder(bottom: pw.BorderSide(width: 1))),
                      children: [
                        pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Text('المادة', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 12 : 10))),
                        pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Center(child: pw.Text('ق', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 12 : 10)))),
                        pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Align(alignment: pw.Alignment.centerLeft, child: pw.Text('السعر', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 12 : 10)))),
                        pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Align(alignment: pw.Alignment.centerLeft, child: pw.Text('المجموع', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 12 : 10)))),
                      ],
                    ),
                    ...invoice.items.map((item) {
                      String itemName = item.productName.trim().isEmpty ? 'غير مصنف' : item.productName;
                      final hasColor = item.variantColor != null && item.variantColor!.isNotEmpty;
                      final hasSize = item.variantSize != null && item.variantSize!.isNotEmpty;
                      if (hasColor || hasSize) {
                        itemName += '\n(';
                        if (hasColor) itemName += item.variantColor!;
                        if (hasColor && hasSize) itemName += ' - ';
                        if (hasSize) itemName += item.variantSize!;
                        itemName += ')';
                      }
                      if (item.discount > 0) {
                        itemName += '\n(خصم: ${_formatPrice(item.discount)})';
                      }
                      return pw.TableRow(
                        children: [
                          pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Text(itemName, style: pw.TextStyle(fontSize: isA4 ? 11 : 9))),
                          pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Center(child: pw.Text(item.quantity.toString(), style: pw.TextStyle(fontSize: isA4 ? 11 : 9)))),
                          pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Align(alignment: pw.Alignment.centerLeft, child: pw.Text(_formatPrice(item.unitPrice), style: pw.TextStyle(fontSize: isA4 ? 11 : 9)))),
                          pw.Padding(padding: const pw.EdgeInsets.all(2), child: pw.Align(alignment: pw.Alignment.centerLeft, child: pw.Text(_formatPrice(item.totalPrice), style: pw.TextStyle(fontSize: isA4 ? 11 : 9)))),
                        ],
                      );
                    }),
                  ],
                ),
                pw.SizedBox(height: 8),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('المجموع:', style: pw.TextStyle(fontSize: isA4 ? 12 : 10)),
                    pw.Text('${_formatPrice(invoice.totalAmount + invoice.discountAmount)} $displayCurrency', style: pw.TextStyle(fontSize: isA4 ? 12 : 10)),
                  ],
                ),
                if (invoice.discountAmount > 0)
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(vertical: 2),
                    child: pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('الخصم:', style: pw.TextStyle(fontSize: isA4 ? 12 : 11, color: PdfColors.red)),
                        pw.Text('-${_formatPrice(invoice.discountAmount)} $displayCurrency', style: pw.TextStyle(fontSize: isA4 ? 12 : 11, color: PdfColors.red)),
                      ],
                    ),
                  ),
                pw.Divider(thickness: 1, color: PdfColors.grey300),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('المجموع الكلي:', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 15 : 12)),
                    pw.Text('${_formatPrice(invoice.totalAmount)} $displayCurrency', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 15 : 12)),
                  ],
                ),
                if (customerBalance != null) ...[
                  pw.SizedBox(height: 10),
                  pw.Divider(thickness: 0.5, borderStyle: pw.BorderStyle.dashed),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('الديون السابقة:', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                      pw.Text('${_formatPrice(customerBalance - (invoice.totalAmount - invoice.paidAmount))} $displayCurrency', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                    ],
                  ),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('المتبقي من هذه الفاتورة:', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                      pw.Text('${_formatPrice(invoice.totalAmount - invoice.paidAmount)} $displayCurrency', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                    ],
                  ),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('إجمالي الديون (Balance):', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 13 : 11)),
                      pw.Text('${_formatPrice(customerBalance)} $displayCurrency', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 13 : 11)),
                    ],
                  ),
                ],
                pw.SizedBox(height: 20),
                pw.Divider(),
                pw.Center(child: pw.Text('شكراً لزيارتكم', style: pw.TextStyle(fontSize: isA4 ? 14 : 12, fontWeight: pw.FontWeight.bold))),
              ],
            ),
          );
        },
      ),
    );

    final bytes = await pdf.save();
    await _printPdf(bytes, settings.receiptPrinterId, format: pageFormat, useDirectPrint: useDirectPrint || (settings.receiptPrinterId != null), isLabel: false, selectedSettings: settings);
  }

  Future<void> printBarcodeLabel({
    required String name,
    required String barcode,
    required double price,
    required String currency,
    String? category,
    int count = 1,
    bool showName = true,
    bool showPrice = false,
    bool showBarcodeText = true,
  }) async {
    await printAllBarcodeLabels(
      items: [(name: name, barcode: barcode, price: price, count: count)],
      currency: currency,
      showName: showName,
      showPrice: showPrice,
      showBarcodeText: showBarcodeText,
    );
  }

  Future<void> printAllBarcodeLabels({
    required List<LabelItem> items,
    required String currency,
    bool showName = true,
    bool showPrice = false,
    bool showBarcodeText = true,
  }) async {
    final settings = await _repo.getSettings();
    await _printLabels(items, settings, currency: currency, showName: showName,
        showPrice: showPrice, showCode: showBarcodeText);
  }

  Future<void> _printLabels(List<LabelItem> items, PrinterSettings settings, {
    String currency = '', bool showName = true, bool showPrice = false,
    bool showCode = true, double? testHeight,
  }) async {
    if (items.isEmpty) throw const PrinterFailure('اختر منتجاً للطباعة.');
    final printer = settings.labelPrinterId;
    final font = await _loadArabicFont();
    Future<Uint8List> render(BarcodeLabel label) async {
      for (final item in items) {
        label.validate(item);
      }
      final pdf = pw.Document();
      for (final item in items) {
        for (var i = 0; i < item.count; i++) {
          pdf.addPage(label.page(item, font, showName: showName, showCode: showCode,
            price: showPrice ? '${_formatPrice(item.price)} $currency' : null));
        }
      }
      return pdf.save();
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows &&
        settings.canUseDriverPaper && settings.useWindowsLabelPaper) {
      // Build after the driver reports the actual stock and hard margins.
      // Never append a line feed or a second paper gap between PDF pages.
      PrinterFailure? problem;
      Future<Uint8List> layout(PdfPageFormat paper) async {
        try {
          return await render(BarcodeLabel.fromPrinter(paper));
        } catch (error) {
          // Windows deletes the job without completing the Dart future when
          // the callback throws. Empty bytes abort before any StartPage.
          problem = error is PrinterFailure ? error :
              const PrinterFailure('تعذّر تجهيز الملصق. تحقق من إعدادات الورق.');
          return Uint8List(0);
        }
      }

      try {
        if (printer == null || printer.isEmpty) {
          await Printing.layoutPdf(name: 'ملصقات الباركود', onLayout: layout,
              usePrinterSettings: true, dynamicLayout: true);
        } else {
          final selected = (await Printing.listPrinters()).firstWhere(
            (p) => p.name == printer || p.url == printer,
            orElse: () => throw const PrinterFailure('طابعة الملصقات المحفوظة غير متاحة.'),
          );
          if (!await Printing.directPrintPdf(printer: selected, name: 'ملصقات الباركود',
              onLayout: layout, usePrinterSettings: true, dynamicLayout: true)) {
            throw const PrinterFailure('تعذّر إرسال الملصقات للطابعة المختارة.');
          }
        }
      } catch (_) {
        if (problem != null) throw problem!;
        rethrow;
      }
      if (problem != null) throw problem!;
      return;
    }

    final label = BarcodeLabel(settings.customWidth, testHeight ?? settings.customHeight);
    final bytes = await render(label);
    final zplBluetooth = settings.useBluetoothForLabels && settings.labelProtocol == LabelPrinterProtocol.zpl;
    if (settings.labelProtocol == LabelPrinterProtocol.tspl || zplBluetooth) {
      final commands = _pages(bytes, 203.2).map(zplBluetooth ? zplPage : tsplPage);
      if (settings.useBluetoothForLabels) {
        await bluetoothPrinterProvider.send(settings.bluetoothLabelPrinterMac, commands);
        return;
      }
      if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows || printer == null || printer.isEmpty) {
        throw const PrinterFailure('اختر طابعة TSPL من إعدادات الأجهزة.');
      }
      final batch = BytesBuilder(copy: false);
      await for (final page in commands) {
        batch.add(page);
      }
      if (batch.isEmpty || !await WindowsPrinter.printRawData(
          printerName: printer, data: batch.takeBytes(), useRawDatatype: true)) {
        throw const PrinterFailure('تعذّر إرسال الملصقات للطابعة المختارة.');
      }
      return;
    }
    await _printPdf(bytes, printer, format: label.format,
      useDirectPrint: true, isLabel: true, dynamicLayout: false,
      selectedSettings: settings);
  }

  Future<void> printBlankLabelTest({double? heightMm}) async {
    await _printLabels([for (var i = 1; i <= 3; i++)
      (name: 'اختبار $i', barcode: '12345678', price: 0.0, count: 1)],
      await _repo.getSettings(), testHeight: heightMm);
  }

  Future<void> printPurchaseInvoice(PurchaseInvoiceModel invoice) async {
    final settings = await _repo.getSettings();
    final arabicFont = await _loadArabicFont();
    
    PdfPageFormat pageFormat;
    bool isA4 = false;
    
    if (settings.receiptPreset == ReceiptPreset.custom) {
      pageFormat = PdfPageFormat(
        settings.customWidth * PdfPageFormat.mm,
        settings.customHeight > 0 ? settings.customHeight * PdfPageFormat.mm : 500 * PdfPageFormat.mm,
        marginAll: settings.customMargin * PdfPageFormat.mm,
      );
      isA4 = settings.customWidth > 150;
    } else {
      switch (settings.receiptPreset) {
        case ReceiptPreset.a4:
          pageFormat = PdfPageFormat.a4;
          isA4 = true;
          break;
        case ReceiptPreset.thermal58:
          pageFormat = PdfPageFormat.roll57;
          break;
        case ReceiptPreset.thermal80:
        default:
          pageFormat = PdfPageFormat.roll80;
          break;
      }
    }

    final pdf = pw.Document();

    pdf.addPage(
      pw.Page(
        pageFormat: pageFormat,
        theme: _createTheme(arabicFont),
        build: (pw.Context context) {
          return pw.Directionality(
            textDirection: pw.TextDirection.rtl,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Center(child: pw.Text('فاتورة شراء / PURCHASE INVOICE', style: pw.TextStyle(fontSize: isA4 ? 20 : 16, fontWeight: pw.FontWeight.bold))),
                pw.Divider(),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('المورد: ${invoice.supplierName ?? invoice.supplierId}', style: pw.TextStyle(fontSize: isA4 ? 12 : 10)),
                        pw.Text('التاريخ: ${invoice.date.toString().substring(0, 16)}', style: pw.TextStyle(fontSize: isA4 ? 11 : 9)),
                        pw.Text('رقم الفاتورة: ${invoice.id.substring(0, 8)}', style: pw.TextStyle(fontSize: isA4 ? 10 : 8)),
                      ],
                    ),
                  ],
                ),
                pw.Divider(),
                pw.Table(
                  border: pw.TableBorder.all(width: 0.5, color: PdfColors.grey400),
                  children: [
                    pw.TableRow(children: [
                      pw.Text('المادة', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 11 : 9)),
                      pw.Text('الكمية', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 11 : 9)),
                      pw.Text('السعر', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 11 : 9)),
                      pw.Text('الإجمالي', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 11 : 9)),
                    ]),
                    ...invoice.items.map((item) => pw.TableRow(children: [
                          pw.Text(item.productName, style: pw.TextStyle(fontSize: isA4 ? 10 : 8)),
                          pw.Text(item.quantity.toString(), style: pw.TextStyle(fontSize: isA4 ? 10 : 8)),
                          pw.Text(_formatPrice(item.unitCost), style: pw.TextStyle(fontSize: isA4 ? 10 : 8)),
                          pw.Text(_formatPrice(item.totalCost), style: pw.TextStyle(fontSize: isA4 ? 10 : 8)),
                        ])),
                  ],
                ),
                pw.Divider(),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('الإجمالي النهائي:', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 14 : 12)),
                    pw.Text('${_formatPrice(invoice.totalAmount)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: isA4 ? 14 : 12)),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );

    final Uint8List pdfBytes = await pdf.save();
    await _printPdf(pdfBytes, settings.receiptPrinterId, format: pageFormat, useDirectPrint: settings.receiptPrinterId != null, isLabel: false, selectedSettings: settings);
  }

  // Start rendering only after the selected Bluetooth socket is open.
  Stream<PdfRaster> _pages(Uint8List bytes, double dpi) async* {
    yield* Printing.raster(bytes, dpi: dpi);
  }

  Future<void> _printPdf(Uint8List pdfBytes, String? printerName, {PdfPageFormat? format, bool useDirectPrint = false, bool isLabel = false, bool usePrinterSettings = false, bool dynamicLayout = true, PrinterSettings? selectedSettings}) async {
    final settings = selectedSettings ?? await _repo.getSettings();
    final effectiveFormat = format ?? PdfPageFormat.roll80;

    if (isLabel ? settings.useBluetoothForLabels : settings.useBluetooth) {
      final mac = isLabel ? settings.bluetoothLabelPrinterMac : settings.bluetoothPrinterMac;
      final dots = switch (settings.receiptPreset) {
        ReceiptPreset.thermal58 => 384,
        ReceiptPreset.thermal80 => 576,
        _ => null,
      };
      final dpi = isLabel || dots == null ? 203.2 : dots * 72 / effectiveFormat.width;
      final pages = _pages(pdfBytes, dpi);
      await bluetoothPrinterProvider.send(mac,
        pages.map((page) => escPosPage(page, receipt: !isLabel)));
      return;
    }

    if (isLabel && printerName != null && printerName.isNotEmpty) {
      final printer = (await Printing.listPrinters()).firstWhere(
        (p) => p.name == printerName || p.url == printerName,
        orElse: () => throw const PrinterFailure('طابعة الملصقات المحفوظة غير متاحة.'),
      );
      if (!await Printing.directPrintPdf(printer: printer, onLayout: (_) async => pdfBytes,
          format: effectiveFormat, usePrinterSettings: false, dynamicLayout: false)) {
        throw const PrinterFailure('تعذّر إرسال الملصقات للطابعة المختارة.');
      }
      return;
    }

    if (useDirectPrint && printerName != null && printerName.isNotEmpty) {
      try {
        final printers = await Printing.listPrinters();
        // Try exact match first, then partial name match
        Printer? printer;
        try {
          printer = printers.firstWhere((p) => p.name == printerName || p.url == printerName);
        } catch (_) {
          try {
            printer = printers.firstWhere((p) => p.name.toLowerCase().contains(printerName.toLowerCase()));
          } catch (_) {
            printer = Printer(url: printerName, name: printerName);
          }
        }

        await Printing.directPrintPdf(
          printer: printer,
          onLayout: (PdfPageFormat f) async => pdfBytes,
          format: effectiveFormat,
          usePrinterSettings: usePrinterSettings,
          dynamicLayout: dynamicLayout,
        );
        return;
      } catch (e) {
        debugPrint('Direct print failed: $e. Falling back to layoutPdf.');
      }
    }

    final sent = await Printing.layoutPdf(
      forceCustomPrintPaper: isLabel,
      format: effectiveFormat,
      dynamicLayout: dynamicLayout,
      onLayout: (PdfPageFormat f) async => pdfBytes,
      name: isLabel ? 'ملصقات الباركود' : 'وصل',
    );
    if (!sent) throw const PrinterFailure('لم يُرسل طلب الطباعة.');
  }

  Future<void> openCashDrawer() async {
    final settings = await _repo.getSettings();
    if (settings.useBluetooth) {
      await bluetoothPrinterProvider.send(settings.bluetoothPrinterMac, Stream.value([27, 112, 0, 25, 250]));
      return;
    }
    if (settings.receiptPrinterId == null || settings.receiptPrinterId!.isEmpty) return;

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      try {
        final bytes = [27, 112, 48, 25, 250];
        await WindowsPrinter.printRawData(
          printerName: settings.receiptPrinterId!,
          data: Uint8List.fromList(bytes),
          useRawDatatype: true,
        );
      } catch (e) {
        debugPrint('Failed to open cash drawer: $e');
      }
    }
  }

  String _formatPrice(double price) {
    if (price % 1 == 0) {
      return price.toInt().toString();
    }
    return price.toStringAsFixed(2);
  }

  Future<void> printTestPage({required bool isReceipt}) async {
    final settings = await _repo.getSettings();
    final arabicFont = await _loadArabicFont();
    final pdf = pw.Document();

    if (!isReceipt) {
      await _printLabels([(name: 'اختبار الطباعة', barcode: '12345678', price: 0.0, count: 1)], settings);
      return;
    }
    final format = settings.receiptPreset == ReceiptPreset.custom
        ? PdfPageFormat(settings.customWidth * PdfPageFormat.mm, (settings.customHeight > 0 ? settings.customHeight : 100) * PdfPageFormat.mm, marginAll: settings.customMargin * PdfPageFormat.mm)
        : settings.receiptPreset == ReceiptPreset.thermal58 ? PdfPageFormat.roll57 : PdfPageFormat.roll80;

    pdf.addPage(
      pw.Page(
        pageFormat: format,
        theme: _createTheme(arabicFont),
        build: (context) => pw.Directionality(
          textDirection: pw.TextDirection.rtl,
          child: pw.Center(
            child: pw.Column(
              mainAxisAlignment: pw.MainAxisAlignment.center,
              children: [
                pw.Text('صفحة اختبار الطباعة', style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 10),
                pw.Text('العرض: ${format.width / PdfPageFormat.mm} mm'),
                if (format.height.isFinite) pw.Text('الارتفاع: ${format.height / PdfPageFormat.mm} mm'),
                pw.Text('الحاشية: ${settings.customMargin} mm'),
                pw.SizedBox(height: 10),
                pw.BarcodeWidget(
                  barcode: pw.Barcode.code128(),
                  data: 'TEST123456',
                  width: format.availableWidth * 0.8,
                  height: 30,
                  textStyle: pw.TextStyle(font: arabicFont, fontSize: 10),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final bytes = await pdf.save();
    final printerId = isReceipt ? settings.receiptPrinterId : settings.labelPrinterId;
    await _printPdf(bytes, printerId, format: format, useDirectPrint: printerId != null && printerId.isNotEmpty, isLabel: !isReceipt, selectedSettings: settings);
  }

  Future<void> printShiftReport({
    required ShiftSessionModel shift,
    required double actualCash,
    required double expectedCash,
  }) async {
    final settings = await _repo.getSettings();
    final arabicFont = await _loadArabicFont();
    final pdf = pw.Document();
    final diff = actualCash - expectedCash;

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.roll80,
        build: (context) => pw.Directionality(
          textDirection: pw.TextDirection.rtl,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Center(child: pw.Text('تقرير إغلاق الشفت', style: pw.TextStyle(font: arabicFont, fontSize: 16, fontWeight: pw.FontWeight.bold))),
              pw.Divider(),
              pw.Text('الموظف: ${shift.staffName}', style: pw.TextStyle(font: arabicFont, fontSize: 12)),
              pw.Text('بداية الشفت: ${shift.startTime.toString().substring(0, 16)}', style: pw.TextStyle(font: arabicFont, fontSize: 12)),
              pw.Text('إغلاق الشفت: ${DateTime.now().toString().substring(0, 16)}', style: pw.TextStyle(font: arabicFont, fontSize: 12)),
              pw.SizedBox(height: 10),
              _row(arabicFont, 'الرصيد الافتتاحي:', '${shift.openingBalance.toStringAsFixed(0)}'),
              _row(arabicFont, 'المتوقع في الصندوق:', '${expectedCash.toStringAsFixed(0)}'),
              _row(arabicFont, 'الفعلي في الصندوق:', '${actualCash.toStringAsFixed(0)}'),
              pw.Divider(),
              _row(arabicFont, 'الفارق:', '${diff.toStringAsFixed(0)}', isBold: true),
              pw.SizedBox(height: 10),
              pw.Center(child: pw.Text('--- نهاية التقرير ---', style: pw.TextStyle(font: arabicFont, fontSize: 10))),
            ],
          ),
        ),
      ),
    );

    final bytes = await pdf.save();
    await _printPdf(bytes, settings.receiptPrinterId, format: PdfPageFormat.roll80, useDirectPrint: true);
  }

  Future<void> printFinancialReport({
    required BusinessReport report,
    required DateTime start,
    required DateTime end,
    String? staffName,
  }) async {
    final settings = await _repo.getSettings();
    final arabicFont = await _loadArabicFont();
    final pdf = pw.Document();
    final fmt = DateFormat('dd/MM/yyyy');

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.roll80,
        build: (context) => pw.Directionality(
          textDirection: pw.TextDirection.rtl,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Center(child: pw.Text('تقرير مالي ملخص', style: pw.TextStyle(font: arabicFont, fontSize: 16, fontWeight: pw.FontWeight.bold))),
              pw.Center(child: pw.Text('${fmt.format(start)} - ${fmt.format(end)}', style: pw.TextStyle(font: arabicFont, fontSize: 10))),
              if (staffName != null) pw.Center(child: pw.Text('الموظف: $staffName', style: pw.TextStyle(font: arabicFont, fontSize: 10))),
              pw.Divider(),
              _row(arabicFont, 'إجمالي المبيعات:', '${report.totalSales.toStringAsFixed(0)}'),
              _row(arabicFont, 'عدد الفواتير:', '${report.salesCount}'),
              _row(arabicFont, 'مبيعات الأونلاين:', '${report.onlineSales.toStringAsFixed(0)}'),
              pw.Divider(),
              _row(arabicFont, 'إجمالي المشتريات:', '${report.totalPurchases.toStringAsFixed(0)}'),
              _row(arabicFont, 'إجمالي المصاريف:', '${report.totalExpenses.toStringAsFixed(0)}'),
              pw.Divider(),
              _row(arabicFont, 'صافي الربح:', '${report.netProfit.toStringAsFixed(0)}', isBold: true),
              pw.SizedBox(height: 10),
              pw.Text('المبيعات حسب التصنيف:', style: pw.TextStyle(font: arabicFont, fontSize: 10, fontWeight: pw.FontWeight.bold)),
              ...report.salesByCategory.entries.take(5).map((e) => _row(arabicFont, '- ${e.key}:', '${e.value.toStringAsFixed(0)}')),
              pw.SizedBox(height: 10),
              pw.Center(child: pw.Text('--- نهاية التقرير ---', style: pw.TextStyle(font: arabicFont, fontSize: 8))),
            ],
          ),
        ),
      ),
    );

    final bytes = await pdf.save();
    await _printPdf(bytes, settings.receiptPrinterId, format: PdfPageFormat.roll80, useDirectPrint: true);
  }

  pw.Widget _row(pw.Font font, String label, String value, {bool isBold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(label, style: pw.TextStyle(font: font, fontSize: 11, fontWeight: isBold ? pw.FontWeight.bold : null)),
          pw.Text(value, style: pw.TextStyle(font: font, fontSize: 11, fontWeight: isBold ? pw.FontWeight.bold : null)),
        ],
      ),
    );
  }
}

final printingServiceProvider = Provider((ref) => PrintingService(ref.watch(printerSettingsRepositoryProvider)));

Future<void> showPrintFailure(BuildContext context, Future<void> job) async {
  try {
    await job;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e is PrinterFailure ? e.message : 'تعذّرت الطباعة. تحقق من إعدادات الطابعة والورق.'),
      ));
    }
  }
}
