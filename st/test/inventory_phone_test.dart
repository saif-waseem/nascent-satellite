import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_models/src/widgets/inventory_balance_list.dart';

void main() {
  const p = ProductModel(
    id: 'p',
    tenantId: 't',
    name: 'كتاب',
    category: 'عام',
    description: '',
    price: 100,
    stockQuantity: 10,
  );
  testWidgets('phone shows changes and requires an explicit decision', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await confirmProductImport(
                  context,
                  [
                    p.copyWith(price: 90, stockQuantity: 15),
                    p.copyWith(id: 'q', name: 'قلم'),
                  ],
                  {'p': p},
                  2,
                );
              },
              child: const Text('فتح'),
            ),
          ),
        ),
      ),
    );
    for (final action in ['إلغاء', 'تأكيد وحفظ']) {
      await tester.tap(find.text('فتح'));
      await tester.pumpAndSettle();
      expect(find.text('المخزون: من 10 إلى 15'), findsOneWidget);
      expect(find.text('منتج جديد: قلم'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(result, action == 'تأكيد وحفظ');
    }
  });
  testWidgets('last expanded inventory row scrolls above add button', (
    tester,
  ) async {
    String? opened;
    await tester.binding.setSurfaceSize(const Size(360, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InventoryBalanceList(
            products: [
              p.copyWith(id: '1'),
              p.copyWith(id: '2'),
              p.copyWith(name: 'آخر'),
            ],
            showCost: true,
            onOpenRecord: (product) => opened=product.id,
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () {},
            label: const Text('إضافة منتج جديد'),
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('الرصيد:').first);
    expect(opened, '1');
    await tester.tap(find.text('آخر'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.text('الرصيد غير موزّع على مواقع تخزين')).dy,
      lessThan(tester.getTopLeft(find.byType(FloatingActionButton)).dy),
    );
  });
}
