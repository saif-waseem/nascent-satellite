import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/transfer.dart';

class NoLedgerWrites implements TransferData {
  @override
  Future<Rows> read(bool cloud) => throw StateError('unexpected read');
  @override
  Future<void> checkPending() => throw StateError('unexpected data check');
  @override
  Future<void> save(Rows rows, bool cloud) =>
      throw StateError('unexpected write');
}

void main() {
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
              if (refreshes == 1)
                throw const FormatException('تعذّر تحديث الترخيص');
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
