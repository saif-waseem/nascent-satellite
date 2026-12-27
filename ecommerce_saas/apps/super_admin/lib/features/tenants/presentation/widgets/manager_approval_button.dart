import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gd_lan/device_seat.dart';

class ManagerApprovalButton extends HookWidget {
  final String shop;
  final Future<String> Function(String) issue;
  const ManagerApprovalButton(this.shop, {super.key, this.issue = _issue});
  static Future<String> _issue(String shop) async {
    final token = await FirebaseAuth.instance.currentUser?.getIdToken();
    if (token == null) throw StateError('يلزم اعتماد المالك');
    final response = await DeviceSeat.staff(shop, {
      'op': 'issue',
    }, ownerToken: token);
    return response['code'] as String;
  }

  @override
  Widget build(BuildContext context) {
    final busy = useState(false);
    return OutlinedButton.icon(
      icon: const Icon(Icons.admin_panel_settings_outlined),
      label: Text(busy.value ? 'جارٍ إصدار الرمز…' : 'اعتماد مدير الكاشير'),
      onPressed: busy.value
          ? null
          : () async {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  scrollable: true,
                  title: const Text('إصدار رمز اعتماد المدير؟'),
                  content: Text(
                    'للمتجر $shop فقط عند غياب مدير معتمد. إصدار رمز جديد يلغي السابق. لا تشاركه إلا مع المسؤول عن إعداد الكاشير.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('إلغاء'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('إصدار الرمز'),
                    ),
                  ],
                ),
              );
              if (!context.mounted || confirm != true) return;
              busy.value = true;
              try {
                final code = await issue(shop);
                if (!RegExp(r'^[A-F0-9]{20}$').hasMatch(code))
                  throw StateError('تعذر الإصدار');
                if (!context.mounted) return;
                await showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    scrollable: true,
                    title: const Text('رمز اعتماد مدير الكاشير'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('المتجر $shop • صالح 15 دقيقة لمرة واحدة.'),
                        const SizedBox(height: 12),
                        SelectableText(code, textDirection: TextDirection.ltr),
                        const SizedBox(height: 12),
                        const Text(
                          'في الكاشير افتح الإعدادات ثم الموظفين والأدوار. في باقات الشبكة أكمل الإعداد على الرئيسي.',
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () =>
                            Clipboard.setData(ClipboardData(text: code)),
                        child: const Text('نسخ الرمز'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('إغلاق'),
                      ),
                    ],
                  ),
                );
              } catch (_) {
                if (context.mounted)
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'تعذر إصدار الرمز. تحقق من اعتماد المالك والاشتراك واتصال الخدمة وعدم وجود نقل جارٍ.',
                      ),
                    ),
                  );
              } finally {
                if (context.mounted) busy.value = false;
              }
            },
    );
  }
}
