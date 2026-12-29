import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/transfer.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class LocalHttp extends HttpOverrides {}

class TestDirectory extends PathProviderPlatform {
  final String path;
  TestDirectory(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class Store extends TransferData {
  int writes = 0, reads = 0;
  @override
  Future<void> checkPending() async {}
  @override
  Future<Rows> read(bool cloud) async {
    if (!cloud) return [];
    reads++;
    return [
      {
        'id': 'staff1',
        'collection': 'staff',
        'body': {'id': 'staff1', 'tenantId': 'demo', 'name': 'employee'},
      },
    ];
  }

  @override
  Future<void> save(
    Rows rows,
    bool cloud, {
    void Function(int, int)? report,
  }) async {
    writes++;
    throw StateError('must not replace existing cloud records');
  }
}

void main() {
  const url = String.fromEnvironment('SUPABASE_URL');
  testWidgets(
    'automatic cutover preserves cloud staff and needs zero taps',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = Store();
      final transfer = <String, dynamic>{
        'id': 'demo-job',
        'source': 'A',
        'target': 'D',
        'automatic': true,
        'autoMover': true,
        'pending': true,
        'waived': true,
        'ready': false,
        'remaining': 1,
      };
      final history = <Map<String, dynamic>>[];
      final old = HttpOverrides.current;
      final original = PathProviderPlatform.instance;
      final temp = await tester.runAsync(
        () => Directory.systemTemp.createTemp('gd-209-transfer-'),
      );
      final server = await tester.runAsync(
        () => HttpServer.bind('127.0.0.1', 38976),
      );
      addTearDown(() async {
        HttpOverrides.global = old;
        PathProviderPlatform.instance = original;
        await server!.close(force: true);
        await temp!.delete(recursive: true);
      });
      HttpOverrides.global = LocalHttp();
      PathProviderPlatform.instance = TestDirectory(temp!.path);
      bool done = false;
      await tester.runAsync(() async {
        server!.listen((req) async {
          final msg =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, dynamic>;
          history.add(msg);
          if (msg['op'] == 'ready') {
            transfer.addAll({'ready': true, 'remaining': 0});
          }
          if (msg['op'] == 'select') {
            transfer.addAll({'claimed': true, 'selected': true});
          }
          req.response.write(
            jsonEncode(
              msg['op'] == 'finish'
                  ? {'pending': false, 'completed': true}
                  : transfer,
            ),
          );
          await req.response.close();
        });
      });
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'demo',
            module: 'pos',
            job: {...transfer},
            data: store,
            onFinished: () async {
              done = true;
            },
          ),
        ),
      );
      for (int i = 0; i < 160 && !done; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 25));
        if (history.lastOrNull?['op'] == 'attention') break;
      }
      expect(done, true, reason: history.map((e) => e['op']).join(','));
      expect(store.writes, 0);
      expect(store.reads, 2);
      expect(history.last['op'], 'finish');
      expect(history.last['verified'], true);
      final count = history.lastWhere((e) => e['op'] == 'progress');
      expect([count['saved'], count['matched'], count['total']], [0, 1, 1]);
      expect(temp.listSync().whereType<File>().length, 1);
    },
    skip: url != 'http://127.0.0.1:38976',
  );
}
