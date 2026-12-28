// Run from po with flutter test --no-pub test/attendance_lan_integration.dart (Node 24 and pwsh).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/gd_lan.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:pos_app/features/staff/data/attendance_repository.dart';
import 'package:shared_models/shared_models.dart';

class TemporarySupport extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  TemporarySupport(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  for (final tier in ['B', 'C_MONTHLY']) {
    test(
      '$tier Dart client and second TLS device exchange punches without cloud',
      () async {
        final root = await Directory.systemTemp.createTemp('gd-clock-');
        final original = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TemporarySupport(root.path);
        FlutterSecureStorage.setMockInitialValues({});
        addTearDown(() async {
          PathProviderPlatform.instance = original;
          await Hive.close();
          await root.delete(recursive: true);
        });
        final process = await Process.start('node', [
          '--no-warnings',
          '../scripts/attendance-lan-fixture.mjs',
          root.path,
          tier,
        ]);
        final errors = process.stderr.transform(utf8.decoder).join();
        final lines = StreamIterator(
          process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );
        addTearDown(() async {
          await process.stdin.close();
          await lines.cancel();
          await process.exitCode.timeout(
            const Duration(seconds: 4),
            onTimeout: () {
              process.kill();
              return -1;
            },
          );
        });
        Future<String> read() async {
          if (!await lines.moveNext().timeout(const Duration(seconds: 10))) {
            fail(await errors);
          }
          return lines.current;
        }

        final shop = 'test-$tier';
        await LanSession.pair(shop, 'pos', await read());
        final lan = await LanSession.open(shop, 'pos');
        await lan.refresh();
        expect(lan.backup != null, tier == 'C_MONTHLY');
        final repo = AttendanceRepository(
          TenantModel(
            id: shop,
            name: 'test',
            adminIds: [],
            createdAt: DateTime(2025),
            isActive: true,
            isPosEnabled: true,
            posTier: tier,
          ),
          call: (_, _) => throw AssertionError('Unexpected cloud request'),
        );
        addTearDown(repo.dispose);
        final feed = StreamIterator(
          repo.watch(shop).timeout(const Duration(seconds: 5)),
        );
        addTearDown(() => feed.cancel().timeout(const Duration(seconds: 2)));
        expect(
          await feed.moveNext().timeout(const Duration(seconds: 6)),
          isTrue,
        );
        expect(feed.current, isEmpty);
        final record = AttendanceModel(
          id: '',
          staffId: 's',
          staffName: 'موظف',
          tenantId: shop,
          checkIn: DateTime(2026, 12, 1, 9),
        );
        await repo.checkIn(record);
        expect(
          await feed.moveNext().timeout(const Duration(seconds: 6)),
          isTrue,
        );
        final open = feed.current.single;
        expect(open.checkOut, isNull);
        await expectLater(repo.checkIn(record), throwsA(isA<LanRejected>()));
        process.stdin.writeln(open.id);
        expect(await read(), open.id);
        await lan.refresh();
        expect(
          await feed.moveNext().timeout(const Duration(seconds: 6)),
          isTrue,
        );
        expect(feed.current.single.checkOut, DateTime(2026, 12, 1, 17));
        expect(await repo.getActiveAttendance(shop, 's'), isNull);
        await repo.checkIn(record.copyWith(checkIn: DateTime(2026, 12, 2, 9)));
        final second = await repo.getActiveAttendance(shop, 's');
        await repo.checkOut(shop, second!.id, DateTime(2026, 12, 2, 16));
        expect(await repo.getAttendanceHistory(shop, 's'), hasLength(2));
        process.stdin.writeln('stop');
        await process.stdin.close();
        expect(await process.exitCode.timeout(const Duration(seconds: 5)), 0);
        await expectLater(repo.checkIn(record), throwsA(isA<IOException>()));
        expect(lan.drafts, isEmpty);
        expect(await repo.getActiveAttendance(shop, 's'), isNull);
      },
    );
  }
}
