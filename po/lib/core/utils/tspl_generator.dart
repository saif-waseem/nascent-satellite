import 'dart:convert';
import 'dart:typed_data';
import 'package:printing/printing.dart';
import 'bluetooth_printing_service.dart';

// Print the same raster as the system driver. Leave paper gap and sensor
// calibration to the printer. Never interpolate product data into commands.
Uint8List tsplPage(PdfRaster page) {
  final stride = (page.width + 7) ~/ 8;
  final data = monochromeRows(page, 0, page.height);
  for (var i = 0; i < data.length; i++) {
    data[i] ^= 255;
  }
  return (BytesBuilder(copy: false)
        ..add(ascii.encode('CLS\r\nBITMAP 0,0,$stride,${page.height},0,'))
        ..add(data)
        ..add(ascii.encode('\r\nPRINT 1,1\r\n')))
      .takeBytes();
}

Uint8List zplPage(PdfRaster page) {
  final stride = (page.width + 7) ~/ 8;
  final data = monochromeRows(page, 0, page.height);
  final hex = StringBuffer();
  for (final byte in data) {
    hex.write(byte.toRadixString(16).padLeft(2, '0').toUpperCase());
  }
  final n = data.length;
  return ascii.encode('^XA^FO0,0^GFA,$n,$n,$stride,$hex^FS^XZ');
}
