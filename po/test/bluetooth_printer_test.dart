import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/utils/bluetooth_printing_service.dart';
import 'package:printing/printing.dart';

void main() {
  const mac = '00:11:22:33:44:55';
  late BluetoothPrinterService service;
  late List<String> calls;
  late bool allowed, enabled, connected, accepted;
  setUp(() {
    calls = [];
    allowed = enabled = connected = accepted = true;
    service = BluetoothPrinterService(
      permission: () async => allowed,
      enabled: () async => enabled,
      paired: () async => [],
      connect: (address) async {
        calls.add(address);
        return connected;
      },
      write: (bytes) async {
        const codec = StandardMessageCodec();
        expect(
          codec.decodeMessage(codec.encodeMessage(bytes)),
          isA<List>().having((l) => l is Uint8List, 'typed byte array', false),
        );
        calls.add('send ${bytes.join(",")}');
        return accepted;
      },
      disconnect: () async {
        calls.add('close');
        return true;
      },
    );
  });

  test(
    'pairing or a stored address cannot replace a fresh connection',
    () async {
      connected = false;
      await expectLater(service.probe(mac), throwsA(isA<PrinterFailure>()));
      expect(calls, [mac, 'close']);
      connected = true;
      await service.probe(mac);
      expect(calls, [mac, 'close', mac, 'close']);
    },
  );

  test(
    'invalid selection, denied permission and disabled radio stop early',
    () async {
      await expectLater(
        service.send(null, Stream.value([1])),
        throwsA(isA<PrinterFailure>()),
      );
      allowed = false;
      await expectLater(service.probe(mac), throwsA(isA<PrinterFailure>()));
      allowed = true;
      enabled = false;
      await expectLater(service.probe(mac), throwsA(isA<PrinterFailure>()));
      expect(calls, isEmpty);
    },
  );

  test('a failed write stops the batch, closes and never retries', () async {
    accepted = false;
    await expectLater(
      service.send(
        mac,
        Stream.fromIterable([
          Uint8List.fromList([255, 0]),
          [2],
        ]),
      ),
      throwsA(isA<PrinterFailure>()),
    );
    expect(calls, [mac, 'send 255,0', 'close']);
    await expectLater(
      service.send(mac, const Stream.empty()),
      throwsA(isA<PrinterFailure>()),
    );
  });

  test(
    'another printer cannot take over the receipt while streaming',
    () async {
      final pages = StreamController<List<int>>();
      final job = service.send(mac, pages.stream);
      await expectLater(
        service.probe('11:22:33:44:55:66'),
        throwsA(isA<PrinterFailure>()),
      );
      pages.add([1]);
      pages.add([2]);
      await pages.close();
      await job;
      expect(calls, [mac, 'send 1', 'send 2', 'close']);
    },
  );

  test('raster failure disconnects and unlocks the next job', () async {
    await expectLater(
      service.send(mac, Stream.error(Exception())),
      throwsA(isA<PrinterFailure>()),
    );
    await service.probe(mac);
    expect(calls, [mac, 'close', mac, 'close']);
  });

  test(
    'ESC/POS raster packs black, transparent and partial bytes correctly',
    () {
      final pixels = Uint8List(9 * 4)
        ..[3] = 255
        ..[35] = 255;
      final page = PdfRaster(9, 1, pixels);
      final bytes = escPosPage(page, receipt: false);
      expect(bytes, [27, 64, 29, 118, 48, 0, 2, 0, 1, 0, 128, 128]);
      expect(escPosPage(page, receipt: true), [...bytes, 10, 10, 10]);
    },
  );

  test('long receipts split into 128-line bands with no feed between them', () {
    final page = PdfRaster(8, 129, Uint8List(8 * 129 * 4));
    final bytes = escPosPage(page, receipt: true);
    expect(bytes.sublist(138), [29, 118, 48, 0, 1, 0, 1, 0, 0, 10, 10, 10]);
  });
}
