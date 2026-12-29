import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:gd_lan/plan_notice.dart';

void main() {
  testWidgets(
    'shows a verified plan once, never on initial or pending activation',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      Widget app(Map<String, dynamic> seat, {String module = 'pos'}) =>
          MaterialApp(
            home: PlanNotice(
              tenant: 'shop',
              module: module,
              license: seat,
              child: const Scaffold(body: Text('ledger')),
            ),
          );
      final seat = <String, dynamic>{
        'tier': 'D',
        'capacity': 10,
        'allowed': true,
      };
      await tester.pumpWidget(app({...seat}));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      seat['planNotice'] = {'from': 'B', 'to': 'D', 'id': 'first'};
      await tester.pumpWidget(
        app({
          ...seat,
          'transfer': {'pending': true},
        }),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(app({...seat}));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('ما الجديد في اشتراك الكاشير'),
        findsOneWidget,
      );
      expect(find.textContaining('مزامنة سحابية'), findsOneWidget);
      expect(find.text('ledger'), findsOneWidget);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
      expect(find.textContaining('تم تحديث اشتراك'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app({...seat}));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app({...seat}, module: 'cars'));
      await tester.pumpAndSettle();
      expect(find.textContaining('عقود السيارات'), findsOneWidget);
    },
  );
}
