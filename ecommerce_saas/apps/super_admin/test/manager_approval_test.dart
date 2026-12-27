import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_admin/features/tenants/presentation/widgets/manager_approval_button.dart';

void main() {
  testWidgets(
    'owner approves the selected store explicitly on a small screen',
    (tester) async {
      tester.view.physicalSize = const Size(340, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final shops = <String>[];
      const code = '0123456789ABCDEF0001';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ManagerApprovalButton(
              'test shop',
              issue: (shop) async {
                shops.add(shop);
                return code;
              },
            ),
          ),
        ),
      );
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tap('اعتماد مدير الكاشير');
      expect(find.textContaining('test shop'), findsOneWidget);
      await tap('إلغاء');
      expect(shops, isEmpty);
      await tap('اعتماد مدير الكاشير');
      await tap('إصدار الرمز');
      expect(shops, ['test shop']);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        code,
      );
      expect(find.textContaining('15 دقيقة'), findsOneWidget);
      await tap('إغلاق');
      expect(find.byType(SelectableText), findsNothing);
    },
  );
}
