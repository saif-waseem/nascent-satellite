import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_models/shared_models.dart';
import '../../data/sales_repository.dart';

class ReceiptCopy extends StatelessWidget {
  const ReceiptCopy(this.invoice, {super.key});
  final SalesInvoiceModel invoice;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'نسخ رقم الفاتورة',
    icon: const Icon(Icons.copy_outlined),
    onPressed: () async {
      final messenger = ScaffoldMessenger.of(context);
      String message;
      try {
        await Clipboard.setData(ClipboardData(text: saleReference(invoice)));
        message = 'تم نسخ رقم الفاتورة';
      } catch (_) {
        message = 'تعذّر النسخ';
      }
      if (context.mounted)
        messenger.showSnackBar(SnackBar(content: Text(message)));
    },
  );
}
