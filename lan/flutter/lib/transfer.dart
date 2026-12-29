import 'package:gd_health/gd_health.dart';
import 'master_setup.dart';
import 'pair_code.dart';
import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'device_seat.dart';
import 'gd_lan.dart';

typedef Rows = List<RecordMap>;

abstract class TransferData {
  Future<Rows> read(bool cloud);
  Future<void> save(
    Rows rows,
    bool cloud, {
    void Function(int saved, int matched)? report,
  });
  Future<void> checkPending();
}

String canonical(dynamic value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return '{' +
        keys.map((k) => jsonEncode(k) + ':' + canonical(value[k])).join(',') +
        '}';
  }
  if (value is List) return '[' + value.map(canonical).join(',') + ']';
  if (value is num && value == value.toInt()) return value.toInt().toString();
  return jsonEncode(value);
}

// A shop returning to a previous tier may have closed a formerly open punch.
// Only the check-out may differ, and only in the forward direction.
bool completesAttendance(RecordMap prior, RecordMap? next) {
  if (prior['collection'] != 'attendance' ||
      next == null ||
      prior['body']['checkOut'] != null ||
      next['body']['checkOut'] == null)
    return false;
  final finish = DateTime.tryParse(next['body']['checkOut'].toString());
  final start = DateTime.tryParse(prior['body']['checkIn'].toString());
  if (start == null || finish == null || finish.isBefore(start)) return false;
  return canonical({
        ...prior,
        'body': {...prior['body'], 'checkOut': next['body']['checkOut']},
      }) ==
      canonical(next);
}

String fingerprint(Rows rows) {
  final hashes =
      rows
          .map((r) => sha256.convert(utf8.encode(canonical(r))).toString())
          .toList()
        ..sort();
  return sha256.convert(utf8.encode(hashes.join())).toString();
}

// A blank source contains nothing to insert. The existing cloud store is
// authoritative only if both snapshots are stable and every row belongs to it.
Future<int> verifyPreservedCloud({
  required String tenant,
  required Future<Rows> Function() readCloud,
  required Future<Rows> Function() readSource,
}) async {
  final rows = await readCloud();
  final ids = <(String, String)>{};
  for (final row in rows) {
    final body = row['body'];
    final id = row['id'];
    final collection = row['collection'];
    if (body is! Map ||
        id is! String ||
        id.isEmpty ||
        collection is! String ||
        collection.isEmpty ||
        body['tenantId'] != tenant ||
        body['id'] != id ||
        !ids.add((collection, id))) {
      throw StateError('تعذر التحقق من هوية سجلات السحابة. لم تتغير الباقة.');
    }
  }
  final snapshot = fingerprint(rows);
  if (fingerprint(await readCloud()) != snapshot ||
      (await readSource()).isNotEmpty) {
    throw StateError('تغيّرت البيانات أثناء التحقق. ستبقى الباقة السابقة.');
  }
  return rows.length;
}

bool networkTier(String tier) => tier == 'B' || tier == 'C_MONTHLY';

class TransferPage extends StatefulWidget {
  final String tenant, module;
  final RecordMap job;
  final TransferData data;
  final Future<void> Function()? onFinished;
  final Future<RecordMap> Function()? readStatus;
  const TransferPage({
    super.key,
    required this.tenant,
    required this.module,
    required this.job,
    required this.data,
    this.onFinished,
    this.readStatus,
  });
  @override
  State<TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<TransferPage> {
  late RecordMap job = widget.job;
  late Future<String?> label = DeviceSeat.transferLabel(
    widget.tenant,
    widget.module,
  );
  bool pairing = false;
  String get source => job['source'];
  String get target => job['target'];
  String message = '';
  bool busy = false, done = false;
  int total = 0, saved = 0, matched = 0;
  String stage = '';
  bool attempted = false;
  DateTime? lastSent;
  Future<void> sending = Future.value();

  void count(int written, int existing) {
    if (written < 0 || existing < 0 || written + existing > total)
      throw StateError('عدد سجلات غير مطابق');
    saved = written;
    matched = existing;
    if (mounted) setState(() {});
    final now = DateTime.now();
    if (lastSent != null &&
        now.difference(lastSent!).inSeconds < 4 &&
        written + existing < total)
      return;
    lastSent = now;
    final snapshot = {'total': total, 'saved': written, 'matched': existing};
    sending = sending.then((_) async {
      try {
        await call('progress', snapshot);
      } catch (_) {
        // Do not turn a missed progress notification into a duplicate import.
      }
    });
  }

  @override
  void initState() {
    super.initState();
    scheduleTransfer();
  }

  bool get automaticJob => job['automatic'] == true;
  bool get canMove =>
      job['autoMover'] == true &&
      (job['claimed'] != true || job['selected'] == true);
  bool get needsMaster =>
      (networkTier(source) || networkTier(target)) &&
      !masterConfigured(widget.tenant);

  void scheduleTransfer() {
    if (attempted || !canMove || needsMaster || done || busy) return;
    attempted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || busy || done) return;
      run(performTransfer);
    });
  }

  Future<void> performTransfer() async {
    prepared = null;
    stage = 'فحص المصدر والعمليات المعلّقة';
    await updateStatus();
    if (done || !mounted || !canMove || needsMaster) return;
    if (job['ready'] != true) await ready();
    if (!mounted ||
        done ||
        job['ready'] != true ||
        job['remaining'] != 0 ||
        !canMove)
      return;
    await preview(automatic: true);
    if (mounted && prepared != null) await finish();
  }

  Future<void> reportAttention() async {
    try {
      await sending;
      await call('attention');
    } catch (_) {
      // A failed status report cannot grant readiness or trigger a second copy.
    }
  }

  Rows? prepared;
  Future<RecordMap> call(String op, [RecordMap? extra]) => DeviceSeat.transfer(
    widget.tenant,
    widget.module,
    {'id': job['id'], 'op': op, ...?extra},
  );
  Future<Rows> master([Rows? rows]) async {
    if (!Platform.isWindows ||
        !RegExp(
          r'^[A-Za-z0-9_-]+(?: [A-Za-z0-9_-]+)*$',
        ).hasMatch(widget.tenant))
      throw StateError('أكمل النقل من الحاسبة الرئيسية على Windows');
    final root = File(Platform.resolvedExecutable).parent.path + '/master';
    final config = File(
      '${Platform.environment['LOCALAPPDATA']}/GD ART/LAN/${widget.tenant}/server.json',
    );
    if (!config.existsSync())
      throw StateError('أعدّ الرئيسية أولاً من إدارة الأجهزة');
    final tmp = await (await getApplicationSupportDirectory()).createTemp(
      'tier-',
    );
    final output = File('${tmp.path}/result.json');
    try {
      final process = await Process.start('$root/node.exe', [
        '$root/transfer.mjs',
        config.path,
        widget.module,
        rows == null ? 'export' : 'import',
        output.path,
      ]);
      final errors = process.stderr.transform(utf8.decoder).join();
      if (rows != null)
        process.stdin.add(
          utf8.encode(jsonEncode({'tenant': widget.tenant, 'rows': rows})),
        );
      await process.stdin.close();
      if (await process.exitCode != 0) {
        debugPrint(await errors);
        throw StateError('تعذر نقل قاعدة الرئيسي. راجع التعارضات قبل المتابعة');
      }
      return (jsonDecode(await output.readAsString()) as List)
          .cast<RecordMap>();
    } finally {
      await tmp.delete(recursive: true);
    }
  }

  Future<Rows> read(String tier) =>
      networkTier(tier) ? master() : widget.data.read(tier == 'D');
  @override
  void didUpdateWidget(covariant TransferPage old) {
    super.didUpdateWidget(old);
    if (old.job != widget.job && !busy) {
      if (widget.job['id'] != job['id'] ||
          widget.job['selected'] != true ||
          widget.job['remaining'] != 0)
        prepared = null;
      if (widget.job['id'] != job['id'] ||
          (job['autoMover'] != true && widget.job['autoMover'] == true))
        attempted = false;
      job = widget.job;
      scheduleTransfer();
    }
    if (old.tenant != widget.tenant || old.module != widget.module) {
      label = DeviceSeat.transferLabel(widget.tenant, widget.module);
      prepared = null;
      pairing = false;
    }
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await operation();
    } catch (e) {
      Health.record('sync');
      if (automaticJob && canMove && !done) unawaited(reportAttention());
      message = e is StateError
          ? e.message
          : e is FormatException
          ? e.message
          : e is SocketException || e is TimeoutException
          ? 'تعذّر الاتصال بالخادم. تحقق من الإنترنت وأعد تحديث الحالة.'
          : e.toString();
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          stage = '';
        });
    }
  }

  Future<RecordMap> status() => widget.readStatus?.call() ?? call('status');

  Future<void> refreshLicense() async {
    final refresh = widget.onFinished;
    if (!mounted || refresh == null) return;
    try {
      await refresh();
    } catch (e) {
      if (!mounted) return;
      message = e is FormatException
          ? e.message
          : 'تعذّر تحديث الترخيص. تحقّق من الاتصال ثم حاول مجدداً.';
    }
  }

  Future<void> closeJob(String summary) async {
    // Never replay an import when only the post-transfer refresh failed.
    done = true;
    prepared = null;
    if (mounted) setState(() => completion = summary);
    await refreshLicense();
  }

  String completion = '';

  Future<void> updateStatus() async {
    final update = await status();
    if (update['pending'] == false) {
      await closeJob(
        'انتهى طلب النقل. يمكنك متابعة تحديث الترخيص دون نقل البيانات مجدداً.',
      );
    } else if (update['pending'] == true && update['id'] == job['id']) {
      job = update;
      if (job['selected'] != true || job['remaining'] != 0) prepared = null;
    } else if (update['pending'] == true && update['id'] != null) {
      await closeJob('تغيّر طلب النقل. حدّث الترخيص لعرض الطلب الجديد.');
    } else {
      throw StateError('تعذّر التحقق من حالة النقل.');
    }
  }

  Future<void> checkNetwork() async {
    try {
      await LanSession.preparePrimary(widget.tenant, widget.module);
      final session = await LanSession.open(widget.tenant, widget.module);
      await session.refresh();
      if (session.drafts.isNotEmpty) {
        throw StateError(
          'على هذا الجهاز ${session.drafts.length} مسودة. أوقف طلب النقل من سوبر أدمن وراجع المسودات على الشبكة قبل بدء طلب جديد.',
        );
      }
    } on IOException {
      throw StateError(
        'تعذر الاتصال بالرئيسية. شغّل الكاشير أو العقود على الحاسبة الرئيسية وتأكد من الاتصال بالشبكة نفسها.',
      );
    } on TimeoutException {
      throw StateError(
        'لم ترد الحاسبة الرئيسية. تحقق من تشغيلها وعنوان الشبكة.',
      );
    }
  }

  bool get waitingForMover =>
      job['waived'] == true &&
      job['selected'] != true &&
      (job['claimed'] == true ||
          (networkTier(source) && !masterConfigured(widget.tenant)) ||
          (networkTier(target) && !Platform.isWindows));

  Future<void> ready() async {
    await updateStatus();
    if (done || !mounted || job['ready'] == true || waitingForMover) return;
    await widget.data.checkPending();
    if (source == 'D') {
      final local = await read('A');
      final cloud = {
        for (final row in await read('D')) (row['collection'], row['id']): row,
      };
      for (final row in local) {
        final remote = cloud[(row['collection'], row['id'])];
        if (canonical(remote) != canonical(row) &&
            !completesAttendance(row, remote)) {
          throw StateError(
            'يوجد سجل محلي غير مطابق للسحابة: ${row['collection']} · ${row['id']}. راجع المزامنة قبل النقل.',
          );
        }
      }
    }
    if (networkTier(source)) await checkNetwork();
    final result = await call('ready');
    if (result['pending'] == false) {
      await closeJob('انتهى الطلب. حدّث الترخيص.');
      return;
    }
    if (result['id'] != job['id'] || result['ready'] != true)
      throw StateError('تعذّر تأكيد الفحص. حدّث الحالة.');
    job = result;
  }

  Future<void> setup() async {
    message = await openMasterSetup(widget.tenant, widget.module);
  }

  Future<void> preview({bool automatic = false}) async {
    if (networkTier(source) || networkTier(target)) {
      if (Platform.isWindows && !masterConfigured(widget.tenant)) {
        if (networkTier(source))
          throw StateError(
            'استخدم الرئيسية الأصلية أو استعد نسختها قبل النقل.',
          );
        await setup();
        return;
      }
      await master();
    }
    if (networkTier(source)) await checkNetwork();
    final data = await read(source);
    if (data.isEmpty && target != 'D' && automatic) {
      if ((await read(target)).isNotEmpty) {
        throw StateError('المصدر فارغ وتوجد سجلات في الوجهة. راجع جهاز النقل.');
      }
    } else if (data.isEmpty && target != 'D') {
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('لم يُعثر على أي سجل'),
          content: const Text(
            'تابع فقط إذا كان الاشتراك جديداً وفارغاً بالفعل. وإلا راجع الجهاز المختار والمزامنة.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تأكيد اشتراك فارغ'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    final choice = job['selected'] == true ? job : await call('select');
    if (choice['selected'] != true)
      throw StateError('انتظر اعتماد جميع الأجهزة أو أكمل من الجهاز المختار');
    job = choice;
    prepared = data;
  }

  Future<void> finish() async {
    final rows = prepared!;
    stage = 'التحقق من المصدر وحفظ نسخة الأمان';
    total = rows.length;
    saved = matched = 0;
    lastSent = null;
    if (mounted) setState(() {});
    await widget.data.checkPending();
    final current = await status();
    if (current['pending'] == false) {
      await closeJob('انتهى طلب النقل. حدّث الترخيص للمتابعة.');
      return;
    }
    if (current['id'] != job['id'] ||
        current['selected'] != true ||
        current['remaining'] != 0)
      throw StateError('تغيرت حالة الأجهزة، حدّث الطلب أولاً');
    if (networkTier(source)) await checkNetwork();
    final signature = fingerprint(rows);
    if (fingerprint(await read(source)) != signature)
      throw StateError('تغيّرت بيانات المصدر. أعد المعاينة');
    final root = await getApplicationSupportDirectory();
    final backup = File(
      '${root.path}/transfer-${job['id']}-$signature.json.gz',
    );
    final ordered = rows.toList()
      ..sort(
        (a, b) => canonical([
          a['collection'],
          a['id'],
        ]).compareTo(canonical([b['collection'], b['id']])),
      );
    final bytes = gzip.encode(utf8.encode(canonical(ordered)));
    await backup.writeAsBytes(bytes, flush: true);
    if (fingerprint(
          (jsonDecode(utf8.decode(gzip.decode(await backup.readAsBytes())))
                  as List)
              .cast<RecordMap>(),
        ) !=
        signature)
      throw StateError('تعذّر تأكيد النسخة المحلية');
    var parts = 0;
    if (source == 'D') {
      final encoded = base64Encode(bytes);
      if (encoded.length > 512 * 240000)
        throw StateError('حجم النسخة يتجاوز حد الأرشيف. لم تتغير الباقة');
      for (int start = 0; start < encoded.length; start += 240000) {
        final chunk = encoded.substring(
          start,
          (start + 240000).clamp(0, encoded.length),
        );
        final response = await call('part', {'seq': parts, 'payload': chunk});
        if (response['payload'] != chunk)
          throw StateError('تغيّر الأرشيف. ألغِ طلب النقل وأعده');
        parts++;
        if (mounted)
          setState(
            () => stage =
                'تم تأكيد $parts من ${(encoded.length / 240000).ceil()} جزء من الأرشيف',
          );
      }
    }
    stage = 'نقل البيانات';
    count(0, 0);
    final preserve = target == 'D' && rows.isEmpty;
    if (preserve) {
      stage = 'التحقق من البيانات الموجودة في السحابة دون استبدالها';
      if (mounted) setState(() {});
      final existing = await verifyPreservedCloud(
        tenant: widget.tenant,
        readCloud: () => read(target),
        readSource: () => read(source),
      );
      total = existing;
      count(0, existing);
    } else if (networkTier(target)) {
      final existing = await master();
      final index = {for (final r in rows) (r['collection'], r['id']): r};
      final same = existing
          .where(
            (r) => canonical(index[(r['collection'], r['id'])]) == canonical(r),
          )
          .length;
      if (!networkTier(source)) {
        final imported = await master(rows);
        if (fingerprint(imported) != signature)
          throw StateError('لم تتطابق سجلات الرئيسية');
      } else if (fingerprint(existing) != signature) {
        throw StateError('تغيّرت بيانات الرئيسية');
      }
      count(total - same, same);
    } else {
      await widget.data.save(rows, target == 'D', report: count);
    }
    stage = 'التحقق النهائي من الأرصدة والسجلات';
    if (mounted) setState(() {});
    if (!preserve && signature != fingerprint(await read(target)))
      throw StateError('الأعداد أو الأرصدة غير متطابقة. بقيت الباقة السابقة');
    if (signature != fingerprint(await read(source)))
      throw StateError(
        'تغيرت بيانات المصدر أثناء النقل. راجع السجلات قبل المتابعة',
      );
    await sending;
    final result = await call('finish', {'verified': true, 'parts': parts});
    if (result['completed'] != true) throw StateError('تحقق من حالة الطلب');
    await closeJob(
      'اكتمل التحقق من النقل.' +
          (result['retainUntil'] == null
              ? ''
              : ' نسخة الاسترجاع متاحة حتى ${result['retainUntil']}'),
    );
  }

  @override
  Widget build(BuildContext context) {
    const labels = {
      'products': 'المنتجات',
      'categories': 'التصنيفات',
      'sales': 'فواتير البيع',
      'purchases': 'المشتريات',
      'customers': 'العملاء',
      'suppliers': 'المورّدون',
      'debts': 'حركات الديون',
      'expenses': 'المصروفات',
      'staff': 'الموظفون',
      'roles': 'أدوار الموظفين',
      'attendance': 'الحضور والانصراف',
      'contracts': 'العقود',
    };
    final counts = <String, int>{};
    for (final row in prepared ?? <RecordMap>[]) {
      final key = row['collection'] as String;
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('نقل بيانات الاشتراك')),
      body: ListView(
        padding: const EdgeInsets.all(22),
        children: [
          Text(
            'من ${source.replaceAll('_MONTHLY', '')} إلى ${target.replaceAll('_MONTHLY', '')}',
          ),
          if (!done && automaticJob) ...[
            Text(
              canMove
                  ? 'يجري تطبيق تغيير الباقة تلقائياً. أبقِ البرنامج مفتوحاً حتى يكتمل التحقق.'
                  : 'بانتظار اكتمال تغيير الباقة. لا يلزم ربط هذا الجهاز أو تأكيد النقل.',
            ),
            if (!busy && canMove && needsMaster)
              if (networkTier(target) &&
                  !networkTier(source) &&
                  Platform.isWindows)
                TextButton(
                  onPressed: () => run(() async {
                    await setup();
                    if (!needsMaster && mounted) await performTransfer();
                  }),
                  child: const Text('إعداد الحاسبة الرئيسية'),
                )
              else
                const Text(
                  'أبلغ المسؤول باختيار الحاسبة الرئيسية التي تحمل بيانات الشبكة.',
                ),
            if (!busy && canMove && message.isNotEmpty && !needsMaster)
              TextButton(
                onPressed: () => run(performTransfer),
                child: const Text('إعادة المحاولة'),
              ),
          ] else if (!done && waitingForMover)
            Text(
              networkTier(source) || networkTier(target)
                  ? 'أكمل النقل من الحاسبة الرئيسية على Windows دون انتظار بقية الأجهزة. لا يحتاج هذا الجهاز إلى ربط أو تأكيد. أوقف البيع حتى اكتمال النقل.'
                  : 'النقل جارٍ على جهاز آخر دون انتظار بقية الأجهزة. لا يحتاج هذا الجهاز إلى ربط أو تأكيد. أوقف البيع حتى اكتمال النقل.',
            )
          else if (!done)
            const Text(
              'أوقف البيع على جميع الأجهزة إلى حين اكتمال النقل. اختر جهازاً واحداً لإتمامه بعد مراجعة الأرصدة.',
            ),
          if (source == 'D')
            const Text('تُحفظ نسخة الاسترجاع السحابية شهرين من نجاح النقل.'),
          if (!done)
            FutureBuilder<String?>(
              future: label,
              builder: (_, snapshot) => snapshot.hasData
                  ? Text('رمز هذا الجهاز: ${snapshot.data}')
                  : const SizedBox.shrink(),
            ),
          if (!busy && !done && !automaticJob && waitingForMover)
            TextButton(
              onPressed: () => run(updateStatus),
              child: const Text('تحديث الحالة'),
            )
          else if (!busy && !done && !automaticJob) ...[
            if (job['waived'] == true)
              const Text(
                'سمح سوبر أدمن بالمتابعة دون انتظار بقية الأجهزة. استخدم الجهاز الذي يحمل البيانات.',
              )
            else if (job['ready'] != true && job['remaining'] != null)
              Text('أجهزة تنتظر الفحص: ${job['remaining']}'),
            if (networkTier(source) && job['ready'] != true) ...[
              TextButton(
                onPressed: () => setState(() => pairing = !pairing),
                child: Text(
                  pairing ? 'إغلاق الربط' : 'ربط هذا الجهاز بالرئيسية',
                ),
              ),
              if (pairing)
                PairCode(
                  tenant: widget.tenant,
                  module: widget.module,
                  connected: () async {
                    if (mounted)
                      setState(() {
                        pairing = false;
                        message =
                            'تم الربط. اضغط فحص المعلّقات لتأكيد الجاهزية.';
                      });
                  },
                ),
            ],
            if ((networkTier(source) || networkTier(target)) &&
                Platform.isWindows &&
                (!networkTier(source) || masterConfigured(widget.tenant)))
              TextButton(
                onPressed: () => run(setup),
                child: Text(
                  masterConfigured(widget.tenant)
                      ? 'إدارة الحاسبة الرئيسية'
                      : 'إعداد الحاسبة الرئيسية',
                ),
              ),
            if (masterConfigured(widget.tenant) &&
                (networkTier(source) || networkTier(target)) &&
                job['remaining'] == 0 &&
                prepared == null)
              const Text(
                'إعدادات الرئيسي محفوظة. تابع باختيار هذا الجهاز ومعاينة البيانات.',
              ),
            if (job['ready'] != true)
              FilledButton(
                onPressed: () => run(ready),
                child: const Text('فحص المعلّقات وتأكيد جاهزية هذا الجهاز'),
              )
            else if ((networkTier(source) &&
                    !masterConfigured(widget.tenant)) ||
                (networkTier(target) && !Platform.isWindows))
              const Text(
                'تم فحص هذا الجهاز. أكمل النقل من الحاسبة الرئيسية على Windows.',
              )
            else if (job['remaining'] == 0 &&
                (job['claimed'] != true || job['selected'] == true))
              OutlinedButton(
                onPressed: () => run(() => preview()),
                child: const Text('اختيار هذا الجهاز ومعاينة البيانات'),
              )
            else
              Text(
                'أجهزة تنتظر التأكيد: ${job['remaining']} · أكمل من الجهاز الرئيسي',
              ),
            TextButton(
              onPressed: () => run(updateStatus),
              child: const Text('تحديث الحالة'),
            ),
            if (prepared != null) ...[
              for (final entry in counts.entries)
                Text('${labels[entry.key] ?? entry.key}  ${entry.value}'),
              FilledButton(
                onPressed: () => run(finish),
                child: const Text('حفظ نسخة أمان ونقل البيانات والتحقق منها'),
              ),
            ],
          ],
          if (busy && stage.isNotEmpty) Text(stage),
          if (total > 0 && !done) ...[
            LinearProgressIndicator(value: (matched + saved) / total),
            Text(
              'نُقل $saved • مطابق مسبقاً $matched • المتبقي ${total - saved - matched} من $total',
            ),
          ] else if (busy)
            const LinearProgressIndicator(),
          if (done) Text(completion),
          if (message.isNotEmpty)
            Text(
              automaticJob && !done
                  ? 'تعذر إكمال النقل. بقيت الباقة السابقة. راجع المسؤول.\n$message'
                  : message,
            ),
          if (done && !busy && widget.onFinished != null)
            FilledButton(
              onPressed: () => run(refreshLicense),
              child: const Text('تحديث الترخيص والمتابعة'),
            ),
        ],
      ),
    );
  }
}
