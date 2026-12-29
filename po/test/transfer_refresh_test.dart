import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/transfer.dart';

class NoLedgerWrites implements TransferData {
  @override
  Future<Rows> read(bool cloud) => throw StateError('unexpected read');
  @override
  Future<void> checkPending() => throw StateError('unexpected data check');
  @override
  Future<void> save(Rows rows, bool cloud, {void Function(int, int)? report}) =>
      throw StateError('unexpected write');
}

void main() {
  test(
    'empty source keeps existing cloud staff and rejects unstable or cross-store snapshots',
    () async {
      final row = <String, dynamic>{
        'collection': 'staff',
        'id': 'employee',
        'body': {'id': 'employee', 'tenantId': 'shop', 'role': 'admin'},
      };
      Future<int> check(List<Rows> snapshots, {Rows source = const []}) =>
          verifyPreservedCloud(
            tenant: 'shop',
            readCloud: () async => snapshots.removeAt(0),
            readSource: () async => source,
          );
      expect(
        await check([
          [row],
          [row],
        ]),
        1,
      );
      expect(await check([[], []]), 0);
      await expectLater(
        check([
          [row],
          [],
        ]),
        throwsStateError,
      );
      await expectLater(
        check(
          [
            [row],
            [row],
          ],
          source: [row],
        ),
        throwsStateError,
      );
      await expectLater(
        check([
          [row, row],
        ]),
        throwsStateError,
      );
      await expectLater(
        check([
          [
            {
              ...row,
              'body': {'id': 'employee', 'tenantId': 'other'},
            },
          ],
        ]),
        throwsStateError,
      );
      await expectLater(
        check([
          [
            {
              ...row,
              'body': {'id': 'other', 'tenantId': 'shop'},
            },
          ],
        ]),
        throwsStateError,
      );
    },
  );
  testWidgets(
    'automatic transfer never asks the subscriber to check, pair or approve',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'shop',
            module: 'pos',
            job: {
              'id': 'test',
              'source': 'B',
              'target': 'D',
              'pending': true,
              'ready': false,
              'automatic': true,
              'waived': true,
              'autoMover': false,
            },
            data: NoLedgerWrites(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('لا يلزم ربط'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
    },
  );

  testWidgets(
    'waived B to D secondary waits without pairing or touching the ledger',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      var finished = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'shop',
            module: 'pos',
            job: {
              'id': '1',
              'source': 'B',
              'target': 'D',
              'pending': true,
              'ready': false,
              'waived': true,
              'claimed': true,
              'selected': false,
              'remaining': 3,
            },
            data: NoLedgerWrites(),
            readStatus: () async => {'pending': false},
            onFinished: () async {
              finished++;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('لا يحتاج هذا الجهاز إلى ربط'),
        findsOneWidget,
      );
      expect(find.text('ربط هذا الجهاز بالرئيسية'), findsNothing);
      expect(find.text('فحص المعلّقات وتأكيد جاهزية هذا الجهاز'), findsNothing);
      await tester.tap(find.text('تحديث الحالة'));
      await tester.pumpAndSettle();
      expect(finished, 1);
    },
  );

  testWidgets(
    'automatic request rechecks the server and stops on cancellation without writes',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      int reads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'shop',
            module: 'pos',
            job: {
              'id': '1',
              'source': 'A',
              'target': 'D',
              'autoMover': true,
              'pending': true,
              'remaining': 1,
            },
            data: NoLedgerWrites(),
            readStatus: () async {
              reads++;
              return {'pending': false};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(find.textContaining('انتهى طلب النقل'), findsOneWidget);
    },
  );
  testWidgets(
    'waiver refresh still checks this device, and cancelled jobs never write',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({'seat_key_pos': 'demo'});
      var closed = false;
      final job = <String, dynamic>{
        'id': 'test',
        'source': 'B',
        'target': 'D',
        'pending': true,
        'remaining': 3,
        'ready': false,
      };
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'shop',
            module: 'pos',
            job: job,
            data: NoLedgerWrites(),
            readStatus: () async => closed
                ? {'pending': false}
                : {...job, 'waived': true, 'remaining': 0, 'ready': true},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('رمز هذا الجهاز: '), findsOneWidget);
      expect(find.text('ربط هذا الجهاز بالرئيسية'), findsOneWidget);
      await tester.tap(find.text('تحديث الحالة'));
      await tester.pumpAndSettle();
      expect(find.textContaining('دون انتظار بقية الأجهزة'), findsOneWidget);
      expect(
        find.textContaining('أكمل النقل من الحاسبة الرئيسية'),
        findsOneWidget,
      );
      expect(find.text('اختيار هذا الجهاز ومعاينة البيانات'), findsNothing);
      closed = true;
      await tester.tap(find.text('تحديث الحالة'));
      await tester.pumpAndSettle();
      expect(find.textContaining('انتهى طلب النقل'), findsOneWidget);
    },
  );
  testWidgets(
    'check button revalidates the transfer before touching the ledger',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'shop',
            module: 'cars',
            job: {
              'id': '1',
              'source': 'B',
              'target': 'D',
              'pending': true,
              'remaining': 2,
            },
            data: NoLedgerWrites(),
            readStatus: () async => {'pending': false},
          ),
        ),
      );
      await tester.tap(find.text('فحص المعلّقات وتأكيد جاهزية هذا الجهاز'));
      await tester.pumpAndSettle();
      expect(find.textContaining('انتهى طلب النقل'), findsOneWidget);
      expect(find.textContaining('unexpected'), findsNothing);
    },
  );
  test('label uses the same domain as owner SQL', () {
    expect(DeviceSeat.displayLabel('local', 'pos', 'one'), 'DA93D560');
  });
  testWidgets(
    'a completed transfer only retries the license after a lost reply',
    (tester) async {
      var checks = 0;
      var refreshes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: TransferPage(
            tenant: 'shop',
            module: 'pos',
            job: {
              'id': '1',
              'source': 'A',
              'target': 'B',
              'ready': true,
              'remaining': 0,
            },
            data: NoLedgerWrites(),
            readStatus: () async {
              checks++;
              return {'pending': false};
            },
            onFinished: () async {
              refreshes++;
              if (refreshes == 1) {
                throw const FormatException('تعذّر تحديث الترخيص');
              }
            },
          ),
        ),
      );
      await tester.tap(find.text('تحديث الحالة'));
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      expect(find.text('تعذّر تحديث الترخيص'), findsOneWidget);
      expect(find.text('اختيار هذا الجهاز ومعاينة البيانات'), findsNothing);
      await tester.tap(find.text('تحديث الترخيص والمتابعة'));
      await tester.pumpAndSettle();
      expect(refreshes, 2);
      expect(checks, 1);
      expect(find.text('تعذّر تحديث الترخيص'), findsNothing);
    },
  );
}
