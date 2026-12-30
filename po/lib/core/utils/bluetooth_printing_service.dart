import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:printing/printing.dart';

class PrinterFailure implements Exception {
  const PrinterFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class BluetoothPrinterService {
  BluetoothPrinterService({
    required this.permission,
    required this.enabled,
    required this.paired,
    required this.connect,
    required this.write,
    required this.disconnect,
  });

  final Future<bool> Function() permission;
  final Future<bool> Function() enabled;
  final Future<List<BluetoothInfo>> Function() paired;
  final Future<bool> Function(String mac) connect;
  final Future<bool> Function(List<int>) write;
  final Future<bool> Function() disconnect;
  bool _busy = false;

  Future<void> _checkAdapter() async {
    if (!await permission()) {
      throw const PrinterFailure(
        'اسمح بالوصول إلى الأجهزة القريبة من إعدادات الهاتف.',
      );
    }
    if (!await enabled()) {
      throw const PrinterFailure('شغّل البلوتوث على الهاتف أولاً.');
    }
  }

  Future<List<BluetoothInfo>> getPairedDevices() async {
    await _checkAdapter();
    return paired();
  }

  Future<void> probe(String address) => _session(address, null);

  Future<void> send(String? address, Stream<List<int>> commands) =>
      _session(address, commands);

  // The plugin owns one output stream. Never switch devices mid-invoice.
  Future<void> _session(String? address, Stream<List<int>>? commands) async {
    if (_busy) {
      throw const PrinterFailure('الطابعة مشغولة. انتظر انتهاء الإرسال.');
    }
    final mac = address?.trim() ?? '';
    if (mac.isEmpty ||
        (defaultTargetPlatform == TargetPlatform.android &&
            !RegExp(r'^(?:[a-fA-F0-9]{2}:){5}[a-fA-F0-9]{2}$').hasMatch(mac))) {
      throw const PrinterFailure('اختر طابعة بلوتوث من إعدادات الأجهزة.');
    }
    _busy = true;
    try {
      await _checkAdapter();
      try {
        // Android connect opens a fresh RFCOMM socket to this address.
        // connectionStatus sends a space, which can corrupt printer commands.
        if (!await connect(mac)) {
          throw const PrinterFailure(
            'تعذّر الاتصال بالطابعة. تأكد من تشغيلها وإقرانها بالهاتف.',
          );
        }
        if (commands == null) return;
        var sent = false;
        await for (final bytes in commands.timeout(
          const Duration(seconds: 45),
        )) {
          // Android expects List<Int>. Uint8List is decoded as ByteArray.
          if (bytes.isEmpty ||
              !await write(List<int>.of(bytes, growable: false))) {
            throw const PrinterFailure(
              'تعذّر إكمال الإرسال. تحقق من الورق قبل إعادة الطباعة.',
            );
          }
          sent = true;
        }
        if (!sent) throw const PrinterFailure('لم تتوفر صفحات للطباعة.');
      } finally {
        await disconnect();
      }
    } on PrinterFailure {
      rethrow;
    } catch (_) {
      throw const PrinterFailure(
        'تعذّر تأكيد الإرسال. افحص الطابعة قبل إعادة المحاولة.',
      );
    } finally {
      _busy = false;
    }
  }
}

final bluetoothPrinterProvider = BluetoothPrinterService(
  permission: () async =>
      defaultTargetPlatform != TargetPlatform.android ||
      await PrintBluetoothThermal.isPermissionBluetoothGranted,
  enabled: () => PrintBluetoothThermal.bluetoothEnabled,
  paired: () => PrintBluetoothThermal.pairedBluetooths,
  connect: (mac) => PrintBluetoothThermal.connect(macPrinterAddress: mac),
  write: PrintBluetoothThermal.writeBytes,
  disconnect: () => PrintBluetoothThermal.disconnect,
);

// Rasterize Arabic text in the PDF, then pack monochrome pixels MSB first.
// Use short bands for printers with small buffers. A page is one plugin write
// because the Android plugin prefixes each write with a line feed.
Uint8List escPosPage(PdfRaster page, {required bool receipt}) {
  final width = page.width;
  final height = page.height;
  final rgba = page.pixels;
  final stride = (width + 7) ~/ 8;
  if (stride < 1 ||
      stride > 65535 ||
      height < 1 ||
      rgba.length != width * height * 4) {
    throw const PrinterFailure('أبعاد صفحة الطباعة غير صالحة.');
  }
  final result = BytesBuilder(copy: false)..add([27, 64]);
  for (var y = 0; y < height; y += 128) {
    final rows = (height - y).clamp(1, 128);
    result.add([29, 118, 48, 0, stride & 255, stride >> 8, rows, 0]);
    result.add(monochromeRows(page, y, rows));
  }
  if (receipt) result.add([10, 10, 10]);
  return result.takeBytes();
}

Uint8List monochromeRows(PdfRaster page, int y, int rows) {
  final width = page.width;
  final stride = (width + 7) ~/ 8;
  final rgba = page.pixels;
  final data = Uint8List(rows * stride);
  for (var r = 0; r < rows; r++) {
    var i = (y + r) * width * 4;
    for (var x = 0; x < width; x++, i += 4) {
      final gray =
          (299 * rgba[i] + 587 * rgba[i + 1] + 114 * rgba[i + 2]) ~/ 1000;
      if ((255 - gray) * rgba[i + 3] > 127 * 255) {
        data[r * stride + (x >> 3)] |= 128 >> (x & 7);
      }
    }
  }
  return data;
}
