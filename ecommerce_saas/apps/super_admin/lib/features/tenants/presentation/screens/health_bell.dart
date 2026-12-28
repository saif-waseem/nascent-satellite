import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:gd_health/gd_health.dart';
import 'package:intl/intl.dart' show DateFormat;

class HealthBell extends StatefulWidget {
  const HealthBell({super.key});
  @override
  State<HealthBell> createState() => _HealthBellState();
}

class _HealthBellState extends State<HealthBell> {
  Timer? timer;
  static const bridge = MethodChannel('gd/health');
  bool get android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool background = false, opening = false;
  String? configuredUid;
  Future<void> configure(List rows) async {
    if (!android) return;
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;
      if (configuredUid!=user.uid) {
        final options = Firebase.app().options;
        await bridge.invokeMethod('setup', {
          'uid': user.uid,
          'appId': options.appId,
          'apiKey': options.apiKey,
          'projectId': options.projectId,
          'bucket': options.storageBucket,
          'sender': options.messagingSenderId,
          'publishable': Health.key,
          'last': rows.isEmpty ? '' : rows.first['last_seen'],
        });
        configuredUid=user.uid;
      }
      background = await bridge.invokeMethod<bool>('enabled') ?? false;
    } catch (_) {
      background = false;
    }
  }

  Future<void> handleLaunch() async {
    if (!android || !mounted || opening) return;
    try {
      if (await bridge.invokeMethod<bool>('consume') == true && mounted)
        await open();
    } catch (_) {}
  }

  Future<void> testOrSettings(BuildContext ctx) async {
    Navigator.pop(ctx);
    try {
      await bridge.invokeMethod(background ? 'test' : 'settings');
      if (background && mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'أغلق التطبيق الآن. سيبدأ اختبار الاتصال بعد 30 ثانية وقد يتأخر حسب نظام الهاتف.',
            ),
          ),
        );
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تعذر تشغيل الاختبار.')));
    }
  }

  List items = [];
  bool failed = false, unread = false;
  Future<void>? running;
  static const apps = {
    'pos': 'الكاشير',
    'cars': 'عقود السيارات',
    'store': 'المتجر',
    'admin': 'الأدمن',
    'super': 'سوبر أدمن',
    'test': 'اختبار النظام',
  };
  static const types = {
    'framework': 'خطأ في الواجهة',
    'uncaught': 'خطأ غير معالج',
    'sync': 'تعذرت المزامنة',
    'save': 'مشكلة في حفظ الاشتراك',
    'license': 'مشكلة في الترخيص',
    'startup': 'تعذّر بدء التطبيق',
    'test': 'بلاغ تجريبي',
  };
  @override
  void initState() {
    super.initState();
    if (android) {
      bridge.setMethodCallHandler((call) async {
        if (call.method == 'open') await handleLaunch();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => handleLaunch());
    }
    refresh();
    timer = Timer.periodic(const Duration(minutes: 5), (_) => refresh());
  }

  @override
  void dispose() {
    if (android) bridge.setMethodCallHandler(null);
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh() =>
      running ??= load().whenComplete(() => running = null);
  Future<void> load() async {
    try {
      final token = await FirebaseAuth.instance.currentUser?.getIdToken();
      if (token == null) throw StateError('auth');
      final rows =
          await Health.request({'action': 'list'}, token: token) as List;
      if (!mounted) return;
      await configure(rows);
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final latest = rows.isEmpty ? '' : rows.first['last_seen'] as String;
      final notify =
          latest.isNotEmpty &&
          latest != prefs.getString('health.read') &&
          (items.isEmpty || latest != items.first['last_seen']);
      setState(() {
        items = rows;
        failed = false;
        unread = latest.isNotEmpty && latest != prefs.getString('health.read');
      });
      if (notify && ModalRoute.of(context)?.isCurrent == true)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'تنبيه جديد • ${apps[rows.first['app']]} • ${types[rows.first['category']] ?? rows.first['category']}',
            ),
            action: SnackBarAction(label: 'عرض', onPressed: open),
          ),
        );
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> open() async {
    if (opening) return;
    opening = true;
    try {
      await showReports();
    } finally {
      opening = false;
    }
  }

  Future<void> showReports() async {
    if (!mounted) return;
    await refresh();
    if (!mounted) return;
    final rows = items;
    if (!failed && rows.isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('health.read', rows.first['last_seen']);
      if (android) {
        try {
          await bridge.invokeMethod('read', {'last': rows.first['last_seen']});
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => unread = items != rows);
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تنبيهات التطبيقات'),
          content: SizedBox(
            width: 430,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (failed)
                    const Text(
                      'تعذّر تحديث التنبيهات. تحقّق من الاتصال واعتماد الجهاز.',
                    ),
                  if (android && !failed) ...[
                    Text(
                      background
                          ? 'إشعارات الخلفية مفعّلة. الفحص كل 15 دقيقة تقريباً.'
                          : 'إشعارات الهاتف متوقفة. اسمح بها من الإعدادات ثم افتح الجرس مجدداً.',
                    ),
                    OutlinedButton.icon(
                      onPressed: () => testOrSettings(ctx),
                      icon: const Icon(Icons.notifications_active_outlined),
                      label: Text(
                        background
                            ? 'اختبار إشعار بعد الإغلاق'
                            : 'إعدادات الإشعارات',
                      ),
                    ),
                    const Divider(),
                  ],
                  if (!failed && rows.isEmpty)
                    const Text('لا توجد بلاغات خلال آخر 30 يوماً.'),
                  if (rows.isNotEmpty)
                    const Text(
                      'آخر ظهور لكل نوع من الأعطال. تُجمع البلاغات المتقاربة.',
                    ),
                  for (final row in rows)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${apps[row['app']]} • ${types[row['category']] ?? row['category']}',
                      ),
                      subtitle: Text(
                        "${row['platform']} • البناء ${row['build']} • ${row['hits']} بلاغ\n${DateFormat('yyyy/MM/dd HH:mm').format(DateTime.parse(row['last_seen']).toLocal())}",
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'تنبيهات التطبيقات',
    onPressed: open,
    icon: Badge(
      isLabelVisible: unread || failed,
      label: Text(failed ? '!' : 'جديد'),
      child: const Icon(Icons.notifications_outlined),
    ),
  );
}
