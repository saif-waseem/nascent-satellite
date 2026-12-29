import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/features/sales/data/sales_repository.dart';
import 'package:pos_app/features/sales/presentation/widgets/receipt_copy.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  final sale = SalesInvoiceModel(
    id: 'sale-1',
    tenantId: 'a',
    receiptNumber: '120',
    items: const [],
    totalAmount: 10,
    date: DateTime(2026),
  );
  test('receipt, keyboard, scanner and exact id respect shop', () {
    final sales = [sale.copyWith(id: 'other', tenantId: 'b'), sale];
    for (final input in ['120', '#١٢٠', ' ۱۲۰\r\n', '\u200f120', 'sale-1']) {
      expect(findReceipt(sales, 'a', input), same(sale));
    }
    expect(findReceipt(sales, 'a', '12'), isNull);
    expect(findReceipt(sales, 'a', 'other'), isNull);
    expect(findReceipt(sales, 'c', '120'), isNull);
    expect(
      findReceipt(
        [sale.copyWith(status: SalesInvoiceStatus.draft)],
        'a',
        '120',
      ),
      isNull,
    );
    expect(
      () => findReceipt([...sales, sale.copyWith(id: 'duplicate')], 'a', '120'),
      throwsFormatException,
    );
  });
  testWidgets('copy gives a searchable number even on old receipts', (
    tester,
  ) async {
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    for (final row in [sale, sale.copyWith(receiptNumber: '')]) {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ReceiptCopy(row))),
      );
      await tester.tap(find.byTooltip('نسخ رقم الفاتورة'));
      await tester.pump();
      expect(findReceipt([row], 'a', copied!), same(row));
    }
  });
}
