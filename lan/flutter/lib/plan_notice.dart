import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Render only after the new license and the local store provider agree.
class PlanNotice extends StatefulWidget {
  const PlanNotice({
    super.key,
    required this.tenant,
    required this.module,
    required this.license,
    required this.child,
  });
  final String tenant, module;
  final Map<String, dynamic> license;
  final Widget child;
  @override
  State<PlanNotice> createState() => _PlanNoticeState();
}

class _PlanNoticeState extends State<PlanNotice> {
  static const vault = FlutterSecureStorage();
  static final showing = <String>{};
  String? attempted;
  @override
  void initState() {
    super.initState();
    schedule();
  }

  @override
  void didUpdateWidget(PlanNotice old) {
    super.didUpdateWidget(old);
    schedule();
  }

  void schedule() {
    final info = widget.license['planNotice'];
    if (info is! Map ||
        widget.license['transfer'] != null ||
        widget.license['allowed'] != true)
      return;
    final id = info['id'];
    if (id is! String ||
        id == attempted ||
        info['to'] != widget.license['tier'])
      return;
    attempted = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(present(info, id));
    });
  }

  Future<void> present(Map info, String id) async {
    final key = 'plan-seen/${widget.module}/${widget.tenant}';
    if (!showing.add(key)) return;
    try {
      if (await vault.read(key: key) == id || !mounted || attempted != id)
        return;
      final tier = info['to'];
      const titles = {
        'A': 'A · حفظ محلي',
        'B': 'B · شبكة داخلية',
        'C_MONTHLY': 'C · شبكة ونسخة شهرية',
        'D': 'D · مزامنة سحابية',
      };
      if (!titles.containsKey(tier) || !titles.containsKey(info['from']))
        return;
      final description = switch (tier) {
        'A' =>
          'تُحفظ البيانات على هذا الجهاز. المزامنة عبر الشبكة والسحابة متوقفة.',
        'B' =>
          'تتزامن الأجهزة مع الحاسبة الرئيسية على الشبكة الداخلية، دون نسخ سحابي.',
        'C_MONTHLY' =>
          'تتزامن الأجهزة عبر الشبكة الداخلية. ترفع الحاسبة الرئيسية وحدها نسخة احتياطية شهرية.',
        _ =>
          'تتزامن البيانات عبر الإنترنت بين أجهزة المتجر. لم تعد بحاجة إلى ربط الجهاز بالحاسبة الرئيسية.',
      };
      final capacity = widget.license['capacity'];
      final product = widget.module == 'pos' ? 'الكاشير' : 'عقود السيارات';
      final messenger = ScaffoldMessenger.maybeOf(context);
      final dialog = showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          icon: const Icon(Icons.notifications_active_outlined),
          title: Text('ما الجديد في اشتراك $product؟'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('الباقة السابقة  ${titles[info['from']]}'),
              const SizedBox(height: 6),
              Text(
                'الباقة الحالية  ${titles[tier]}',
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              Text(description),
              const SizedBox(height: 12),
              Text(
                capacity == -1
                    ? 'عدد الأجهزة غير محدود'
                    : 'الحد الجديد للأجهزة  $capacity',
              ),
              const Text('تم تطبيق التغيير تلقائياً.'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );
      await vault.write(key: key, value: id);
      await dialog;
      if (mounted && messenger?.mounted == true) {
        messenger!.showSnackBar(
          SnackBar(
            content: Text('تم تحديث اشتراك $product إلى ${titles[tier]}'),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (_) {
      // A notification failure must not block an already validated license.
    } finally {
      showing.remove(key);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
