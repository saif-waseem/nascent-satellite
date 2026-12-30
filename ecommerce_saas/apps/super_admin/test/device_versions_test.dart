import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_health/device_versions.dart';
import 'package:super_admin/features/tenants/presentation/screens/versions_screen.dart';

void main() {
  const pos = {
    'tenant': 'shop',
    'module': 'pos',
    'platform': 'windows',
    'label': 'CLIENT',
    'version': '1.10.11',
    'build': 212,
    'target': 1,
    'current_patch': 0,
    'next_patch': 1,
    'seen_at': '2026-12-30T11:00:00Z',
  };
  test(
    'a download is not a successful boot; absent or unknown state is not failure',
    () {
      expect(versionState({}), VersionState.missing);
      expect(
        versionState({...pos, 'current_patch': null}),
        VersionState.unknown,
      );
      expect(versionState(pos), VersionState.restart);
      expect(versionState({...pos, 'next_patch': 0}), VersionState.behind);
      expect(versionState({...pos, 'current_patch': 1}), VersionState.active);
      expect(
        versionState({...pos, 'current_patch': 1, 'target': null}),
        VersionState.unknown,
      );
      expect(
        versionState({
          ...pos,
          'current_patch': 0,
          'next_patch': 0,
          'target': 0,
        }),
        VersionState.base,
      );
    },
  );
  test(
    'failed reporting cannot block a seat; throttle unchanged reports only',
    () async {
      var time = DateTime(2026), patch = 0, attempts = 0;
      final reporter = VersionReporter(
        () async => {'current': patch},
        clock: () => time,
      );
      Future<void> send(String shop) => reporter.send('pos', shop, (row) async {
        expect(row['tenant'], shop);
        attempts++;
        if (attempts == 1) throw StateError('offline');
      });
      await send('shop');
      await send('shop');
      expect(attempts, 1);
      time = time.add(const Duration(minutes: 11));
      await send('shop');
      await send('second');
      expect(attempts, 3);
      time = time.add(const Duration(minutes: 2));
      await send('shop');
      expect(attempts, 3);
      time = time.add(const Duration(minutes: 2));
      patch++;
      await send('shop');
      expect(attempts, 4);
      time = time.add(const Duration(hours: 7));
      await send('shop');
      expect(attempts, 5);
    },
  );
  for (final width in [320.0, 1150.0]) {
    testWidgets(
      'owner sees stages, searches shops, updates target at width $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 870);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var requested = 1;
        await tester.pumpWidget(
          MaterialApp(
            home: VersionsScreen(
              shops: const {'shop': 'متجر', 'second': 'آخر'},
              request: (data) async {
                if (data['action'] == 'target') {
                  requested = data['patch'] as int;
                  return {'allowed': true};
                }
                return {
                  'devices': [
                    {...pos, 'target': requested},
                  ],
                  'targets': [
                    {
                      'module': 'pos',
                      'platform': 'windows',
                      'version': '1.10.11',
                      'build': 212,
                      'patch': requested,
                    },
                  ],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(VersionState.restart.title), findsOneWidget);
        expect(find.text(VersionState.missing.title), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'client');
        await tester.pumpAndSettle();
        expect(find.text(VersionState.missing.title), findsNothing);
        await tester.tap(find.byTooltip('التصحيح المنشور'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, '2');
        await tester.pump();
        await tester.tap(find.text('حفظ المقارنة'));
        await tester.pumpAndSettle();
        expect(requested, 2);
        expect(find.text(VersionState.behind.title), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
