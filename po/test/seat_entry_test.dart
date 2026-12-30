import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:gd_lan/seat_guard.dart';

void main() {
  for (final module in ['pos', 'cars']) {
    testWidgets('valid $module seat opens without waiting for server', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({
        'seat/$module/shop':
            '{"tier":"D","allowed":true,"expiry":"2099-01-01T00:00:00Z"}',
      });
      await tester.pumpWidget(
        MaterialApp(
          home: SeatGuard(
            tenant: 'shop',
            module: module,
            tier: 'D',
            child: const Text('dashboard'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('dashboard'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
  }

  testWidgets(
    'device entry resolves the typed code before using the saved store',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: SeatGuard(
            tenant: 'old store',
            module: 'pos',
            tier: 'B',
            activate: (code) async {
              calls.add(code);
              if (calls.length == 1) return false;
              await const FlutterSecureStorage().write(
                key: 'seat/pos/old store',
                value:
                    '{"tier":"B","allowed":true,"expiry":"2099-01-01T00:00:00Z"}',
              );
              return true;
            },
            child: const Text('dashboard'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('old store'), findsOneWidget);
      await tester.enterText(find.byType(TextField), ' POS-TEST ');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(calls, ['POS-TEST']);
      expect(find.text('dashboard'), findsNothing);
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.text('dashboard'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
