import 'manager_approval_button.dart';
import 'package:super_admin/core/services/super_admin_firestore_service.dart';
import 'dart:async';
import 'package:gd_lan/device_seat.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'dart:math';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

import 'package:super_admin/features/shared/providers.dart';
import 'package:shared_models/shared_models.dart';
import 'package:intl/intl.dart' show DateFormat;

class SubscriptionDialog extends HookConsumerWidget {
  final TenantModel tenant;
  final String lang;
  const SubscriptionDialog({
    super.key,
    required this.tenant,
    required this.lang,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = useState(this.tenant);
    final tenant = live.value;
    final busy = useState(false), note = useState(''), failed = useState(false);
    final tab = useState('pos');
    final m = tab.value;
    final cars = m == 'cars', pos = m == 'pos', store = m == 'store';
    final now = DateTime.now();
    final expiry =
        (cars
                ? tenant.carsExpiryDate
                : pos
                ? tenant.posExpiryDate
                : tenant.expiryDate)
            ?.toLocal();
    final enabled = cars
        ? tenant.isCarsEnabled
        : pos
        ? tenant.isPosEnabled
        : tenant.isStoreEnabled;
    final code = cars
        ? tenant.carsActivationCode
        : pos
        ? tenant.posActivationCode
        : tenant.activationCode;
    final oldTier = cars
        ? TenantModel.subscriptionTier(tenant.carsTier)
        : tenant.effectivePosTier;
    final oldLimit = cars ? tenant.carsDeviceLimit : tenant.posDeviceLimit;
    final tier = useState(oldTier);
    final devices = useTextEditingController(text: oldLimit.toString()),
        days = useTextEditingController(text: '30'),
        grace = useTextEditingController(text: tenant.posGraceDays.toString());
    final excel = useState(tenant.posExcelEnabled),
        branches = useState(tenant.posMultiBranchEnabled);
    final action = useState('extend');
    final valid = enabled && expiry != null && expiry.isAfter(now);
    final status = !enabled
        ? 'غير مفعّل'
        : expiry == null
        ? 'تاريخ الانتهاء غير مسجّل'
        : !valid
        ? 'منتهي'
        : !tenant.isActive
        ? 'المتجر معطّل'
        : 'فعّال';
    String date(DateTime d) => DateFormat('yyyy/MM/dd').format(d.toLocal());
    void info(String message, [bool error = false]) {
      if (context.mounted) {
        note.value = message;
        failed.value = error;
      }
    }

    void select(String key) {
      tab.value = key;
      excel.value = tenant.posExcelEnabled;
      branches.value = tenant.posMultiBranchEnabled;
      grace.text = tenant.posGraceDays.toString();
      tier.value = key == 'cars'
          ? TenantModel.subscriptionTier(tenant.carsTier)
          : tenant.effectivePosTier;
      devices.text =
          (key == 'cars' ? tenant.carsDeviceLimit : tenant.posDeviceLimit)
              .toString();
      days.text = '30';
      action.value = 'extend';
      info('');
    }

    final published = useState<Map<String, dynamic>?>(null);
    final checkingPlan = useState(false);
    Future<Map<String,dynamic>> statusFor(String module)=>ref.read(superAdminFirestoreServiceProvider).gateway!.status(tenant.id,module);
    useEffect(() {
      var disposed = false;
      Future.microtask(() async {
        if (disposed) return;
        published.value = null;
        checkingPlan.value = !store;
        if (store) return;
        try {
          final remote = await statusFor(m);
          if (disposed || !context.mounted || remote['tier'] == null) return;
          published.value = remote;
          if (!busy.value &&
              tier.value == oldTier &&
              devices.text == oldLimit.toString()) {
            tier.value = remote['tier'];
            devices.text = remote['capacity'].toString();
          }
        } catch (_) {
          /* A new subscription may not yet have a plan. */
        } finally {
          if (!disposed && context.mounted) checkingPlan.value=false;
        }
      });
      return () {
        disposed = true;
      };
    }, [m, tenant.id]);
    final downloading = useState(false);
    Future<void> download(String module) async {
      if (downloading.value) return;
      downloading.value = true;
      try {
        final token = await FirebaseAuth.instance.currentUser?.getIdToken();
        if (token == null) throw StateError('يلزم اعتماد السوبر أدمن');
        Future<Map<String, dynamic>> request(Map<String, dynamic> data) =>
            DeviceSeat.transfer(tenant.id, module, data, ownerToken: token);
        final items = (await request({'op': 'archives'}))['items'] as List;
        if (items.isEmpty)
          throw StateError('لا توجد نسخة نقل سارية لهذا الاشتراك');
        if (!context.mounted) return;
        final selected = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: const Text('تنزيل نسخة خاصة ببيانات العميل'),
            children: [
              for (final item in items)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, item),
                  child: Text(
                    'متاحة حتى ${DateFormat('yyyy/MM/dd HH:mm').format(DateTime.parse(item['until']).toLocal())}',
                  ),
                ),
            ],
          ),
        );
        if (selected == null) return;
        final buffer = StringBuffer();
        for (int i = 0; i < selected['parts']; i++) {
          final part = await request({
            'op': 'download',
            'id': selected['id'],
            'seq': i,
          });
          if (part['payload'] == null) throw StateError('انتهت صلاحية النسخة');
          buffer.write(part['payload']);
        }
        final bytes = base64Decode(buffer.toString());
        final rows = jsonDecode(utf8.decode(gzip.decode(bytes))) as List;
        if (rows.any((r) => r['body']['tenantId'] != tenant.id))
          throw StateError('النسخة غير مطابقة للمتجر');
        await FilePicker.saveFile(
          fileName: '$module-${selected['id']}.json.gz',
          bytes: bytes,
        );
      } catch (e) {
        info(e.toString(), true);
      } finally {
        if (context.mounted) downloading.value = false;
      }
    }

    Future<void> chooseMover(String label)async{
      final snapshot=published.value;
      if(busy.value||snapshot?['automatic']!=true||snapshot?['claimed']==true)return;
      final id=snapshot?['id'];
      if(id is! String)return;
      busy.value=true;
      try {
        final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
          scrollable:true,
          title:const Text('تحديد جهاز النقل'),
          content:Text('استخدم الجهاز $label لمتجر ${tenant.name} فقط إذا كان يحمل البيانات المطلوبة. عند النقل من الشبكة اختر الحاسبة الرئيسية. يبدأ النقل عند اتصال الجهاز دون تأكيد من المشترك.'),
          actions:[
            TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('رجوع')),
            FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('اعتماد جهاز النقل')),
          ],
        ));
        if(yes!=true||!context.mounted)return;
        final service=ref.read(superAdminFirestoreServiceProvider);
        await service.gateway!.manage(tenant.id,m,{'op':'assign','id':id,'label':label,'confirmed':true});
        final fresh=await statusFor(m);
        if(!context.mounted)return;
        published.value=fresh;
        if(fresh['id']==id && (fresh['devices'] as List?)?.any((d)=>d['mover']==true&&d['label']==label)==true){
          info('تم تحديد جهاز النقل. لا يحتاج المشترك إلى تأكيد.');
        } else {
          info('تغيّرت حالة النقل. راجع آخر تحديث.',true);
        }
      } catch(_){
        info('تعذّر تأكيد الجهاز. حدّث الحالة قبل إعادة المحاولة.',true);
      } finally {
        if(context.mounted)busy.value=false;
      }
    }
    Future<void> reviewTransfer({bool cancel = false, bool waive = false}) async {
      if (busy.value || store) return;
      final shown = published.value;
      if (shown == null) return;
      busy.value = true;
      info('');
      try {
        final service = ref.read(superAdminFirestoreServiceProvider);
        if (waive) {
          final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
            scrollable:true,
            title:const Text('المتابعة بجهاز واحد؟'),
            content:Text('المتجر: ${tenant.name}\nأوقف العمل على جميع الأجهزة. أي بيانات موجودة فقط على جهاز غائب لن تُنقل. تأكد أن الجهاز المتاح يحتوي على البيانات المطلوبة قبل اعتماد النقل.'),
            actions:[
              TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('رجوع')),
              FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('تأكيد تجاوز الانتظار')),
            ],
          ));
          if(yes!=true||!context.mounted)return;
        }
        if (cancel) {
          final yes = await showDialog<bool>(
            context:context, builder:(ctx)=>AlertDialog(
              scrollable:true,
              title:const Text('إلغاء طلب النقل فقط؟'),
              content:Text('تأكد من توقف النقل على جميع الأجهزة وعدم بدء نسخ البيانات. سيبقى اشتراك ${tenant.name} على باقته الحالية. الإلغاء لا يعكس أي نسخ سبق تنفيذه.'),
              actions:[
                TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('رجوع')),
                FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('تأكيد إلغاء الطلب')),
              ],
            ));
          if (yes != true || !context.mounted) return;
        }
        final state = waive ? await service.gateway!.waiveWaiting(tenant.id,m,shown) : cancel
            ? await service.gateway!.cancelTransfer(tenant.id,m,shown)
            : await statusFor(m);
        if (!context.mounted) return;
        published.value = state;
        if (state['pending'] == true) {
          info(state['automatic']==true ? 'يتولى جهاز النقل الفحص تلقائياً.' : state['waived']==true ? 'أكمل من الجهاز الذي يحوي البيانات.' : state['remaining']==0 ? 'تم الفحص. تابع المعاينة على الجهاز الرئيسي.' : 'راجع شاشة النقل على الأجهزة المتاحة.');
          return;
        }
        await service.reconcileTransfer(tenant.id,m);
        final current = await service.readTenantForLicensing(tenant.id);
        if (!context.mounted) return;
        live.value = current;
        tier.value = state['tier'];
        devices.text = state['capacity'].toString();
        action.value = 'plan';
        excel.value = current.posExcelEnabled;
        branches.value = current.posMultiBranchEnabled;
        grace.text = current.posGraceDays.toString();
        info(state['tier'] == shown['target']
            ? 'اكتمل النقل. راجع تفاصيل الباقة الحالية.'
            : 'انتهى طلب النقل دون تغيير الباقة. يمكنك تعديل الاشتراك الآن.');
      } catch (e) {
        info(e is StateError ? e.message : 'تعذّر تأكيد حالة الطلب. حدّث الحالة قبل المحاولة مجدداً.',true);
      } finally {
        if(context.mounted) busy.value=false;
      }
    }

    Future<bool> approveTransfer(
      String module, String current, String target, int limit,
    ) async {
      final state = published.value;
      if (state?['pending'] == true) {
        info('لديك طلب نقل مفتوح. أكمله من أجهزة المحل أو راجع إلغاء الطلب.');
        return false;
      }
      if ((state?['tier'] ?? current) == target) return true;
      final service = ref.read(superAdminFirestoreServiceProvider);
      final result = await service.gateway!.beginTransfer(
        tenant.id,module,state?['tier'] ?? current,target,limit,
      );
      if (result['completed'] == true) return true;
      if(result['pending'] != true || result['id'] == null || result['target'] != target) {
        throw StateError('تعذر تأكيد طلب النقل. حدّث الحالة');
      }
      if(context.mounted) {
        published.value = {...?state,...result,'tier':state?['tier'] ?? current,
            'requestedCapacity':limit,'waived':true};
        info('سُجّل طلب النقل. تبقى الباقة الحالية فعّالة حتى التحقق من البيانات.');
      }
      await service.trackTransfer(tenant,module,target);
      return false;
    }

    Future<void> align(PlanStatus expected) async {
      if (busy.value) return;
      busy.value = true;
      final service = ref.read(superAdminFirestoreServiceProvider);
      try {
        await service.align(tenant, m, expected);
        final fresh = await service.readTenantForLicensing(tenant.id);
        if (!context.mounted) return;
        live.value = fresh;
        published.value = expected;
        info('تم التحقق من تطابق التاريخ والباقة وعدد الأجهزة في القاعدتين');
      } catch (e) {
        info(e.toString(), true);
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    Future<void> submit(bool onlyPublish) async {
      if (busy.value) return;
      busy.value = true;
      info('جارٍ التحقق…');
      bool saved = false;

      try {
        final service = ref.read(superAdminFirestoreServiceProvider);
        if (onlyPublish) {
          final yes = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('نشر بيانات Firebase؟'),
              content: Text(
                'سيُعتمد كود وتاريخ وباقة ${cars ? "العقود" : "الكاشير"} المحفوظة في Firebase لهذا الاشتراك فقط. تاريخ الانتهاء ${expiry == null ? "—" : date(expiry)}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('رجوع'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('نشر'),
                ),
              ],
            ),
          );
          if (yes != true || !context.mounted) {
            info('');
            return;
          }
          try {
            final check = await statusFor(m);
            if(!context.mounted) return;
            published.value=check;
            if(check['pending']==true) {
              info('يوجد طلب نقل مفتوح. لم تُنشر بيانات قديمة.');
              return;
            }
          } catch(e) {
            if(!e.toString().contains('unpublished')) rethrow;
          }
        }
        if (!onlyPublish) {
          final n = int.tryParse(days.text.trim()) ?? 0;
          final limit = store ? 1 : int.tryParse(devices.text.trim()) ?? 0;
          final g = int.tryParse(grace.text.trim()) ?? -1;
          if (limit != -1 && limit < 1)
            throw StateError('حد الأجهزة عدد موجب أو -1 لعدد غير محدود');
          if (pos && g < 0) throw StateError('راجع أيام السماح');
          final plan = action.value == 'plan';
          if (!store && enabled) {
            try {
              final state = await statusFor(m);
              if (!context.mounted) return;
              published.value = state;
              if(state['pending']==true){
                info('يوجد طلب نقل قيد الانتظار. راجع تفاصيله أولاً.');
                return;
              }
              if (LicenseGateway.expiry(state) != expiry?.toUtc())
                throw StateError(
                  'التاريخان مختلفان. اعتمد تاريخ Supabase أو انشر تاريخ Firebase قبل تعديل المدة.',
                );
            } catch (e) {
              if (!e.toString().contains('unpublished')) rethrow;
            }
          }
          if (!plan && (n <= 0 || n > 36500))
            throw StateError('أدخل مدة صحيحة بالأيام');
          final delta = plan
              ? 0
              : action.value == 'reduce'
              ? -n
              : n;
          final end = (expiry != null && expiry.isAfter(now) ? expiry : now)
              .add(Duration(days: delta));
          if (delta < 0 && !end.isAfter(now))
            throw StateError('التقليص يتجاوز المدة المتبقية');
          if (!context.mounted) return;
          final direct = plan && !store && enabled && published.value != null &&
              tier.value != published.value?['tier'] && (limit == -1 ||
                (oldLimit != -1 && limit >= oldLimit));
          final yes = direct ? true : await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('تأكيد التعديل • ${tenant.name}'),
              content: Text(
                [
                  cars
                      ? 'عقود السيارات'
                      : pos
                      ? 'الكاشير'
                      : 'المتجر',
                  if (!store)
                    'الباقة ${tier.value.replaceAll('_MONTHLY', '')}  •  الأجهزة ${limit == -1 ? 'بلا حد' : limit}',
                  if (!plan) 'تاريخ الانتهاء الجديد ${date(end)}',
                  if (plan) 'لن تتغير مدة الاشتراك المحفوظة',
                  if (plan && expiry != null)
                    'سيُنشر الكود المحفوظ وتاريخ الانتهاء ${date(expiry)}',
                  if (!store &&
                      enabled &&
                      tier.value != (published.value?['tier'] ?? oldTier))
                    'يتطلب تغيير الباقة مراجعة نقل البيانات.',
                ].join('\n'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('رجوع'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('تأكيد'),
                ),
              ],
            ),
          );
          if (yes != true || !context.mounted) {
            info('');
            return;
          }
          if (!store &&
              enabled &&
              !await approveTransfer(m, oldTier, tier.value, limit)) {
            return;
          }
          final prefix = cars
              ? 'CAR'
              : pos
              ? 'POS'
              : 'ACT';
          final random = Random.secure();
          final issued =
              '$prefix-${List.generate(12, (_) => random.nextInt(16).toRadixString(16)).join().toUpperCase()}';
          await service.changeSubscription(
            tenant,
            m,
            tier: tier.value,
            limit: limit,
            delta: delta,
            newCode: delta > 0 && (!enabled || code == null || code.isEmpty)
                ? issued
                : null,
            excel: excel.value,
            branches: branches.value,
            grace: pos ? g : 0,
          );
          saved = true;
        }
        final fresh = await service.readTenantForLicensing(tenant.id);
        if (!context.mounted) return;
        live.value = fresh;
        if (onlyPublish) {
          if (LicenseGateway.digest(LicenseGateway.plan(fresh, m)) !=
              LicenseGateway.digest(LicenseGateway.plan(tenant, m)))
            throw StateError('تغيّر الاشتراك. راجع البيانات قبل النشر.');
          final result = <String>[];
          for (final key in [m]) {
            final title = key == 'pos' ? 'الكاشير' : 'العقود';
            try {
              final resultState = await service.gateway!.publish(
                fresh.id,
                key,
                LicenseGateway.plan(fresh, key),
              );
              if (context.mounted) published.value = resultState;
              result.add('$title ✓');
            } catch (e) {
              result.add('$title ✗ ${e is StateError ? e.message : e}');
            }
          }
          info(
            'Supabase • ${fresh.id}\n${result.join('\n')}',
            result.any((s) => s.contains('✗')),
          );
        } else {
          if (!store) {
            final state = await statusFor(m);
            if (!context.mounted) return;
            published.value = state;
            if (!LicenseGateway.matches(LicenseGateway.plan(fresh, m), state))
              throw SyncPending();
          }
          info(store ? 'تم حفظ اشتراك المتجر' : 'تم الحفظ والنشر في Supabase');
        }
      } catch (e) {
        if (e is SyncPending && context.mounted) {
          try {
            final data = await ref
                .read(superAdminFirestoreServiceProvider)
                .readTenantForLicensing(tenant.id);
            if (context.mounted) live.value = data;
          } catch (_) {}
        }
        info(
          saved
              ? 'تم الحفظ. تعذّر تأكيد النشر، أعد النشر فقط دون تجديد.\n$e'
              : e is StateError ? e.message : e.toString(),
          true,
        );
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    Widget field(TextEditingController ctrl, String title) => TextField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(signed: true),
      decoration: InputDecoration(
        labelText: title,
        border: const OutlineInputBorder(),
      ),
    );
    final remote = published.value;
    useEffect((){
      if(store || remote?['pending']!=true) return null;
      var stopped=false, checking=false;
      final timer=Timer.periodic(const Duration(seconds:8),(_) async {
        if(stopped||busy.value||checking)return;
        checking=true;
        try {
          final state=await statusFor(m);
          if(stopped||!context.mounted||busy.value)return;
          if(state['pending']==true && state['id']==remote?['id']){
            published.value=state;
          } else {
            await reviewTransfer();
          }
        } catch (_) {
          // Keep the last acknowledged snapshot visible until the next read.
        } finally { checking=false; }
      });
      return () { stopped=true; timer.cancel(); };
    },[tenant.id,m,remote?['pending'],remote?['id']]);
    final counters=remote?['progress'];
    final total=counters?['total'] as int? ?? 0;
    final savedCount=counters?['saved'] as int? ?? 0;
    final matched=counters?['matched'] as int? ?? 0;
    final remoteDate = DateTime.tryParse(
      remote?['expiry']?.toString() ?? '',
    )?.toLocal();
    final different =
        remote != null &&
        (remote['tier'] != oldTier ||
            remote['capacity'] != oldLimit ||
            remoteDate?.toUtc() != expiry?.toUtc() ||
            remote['active'] != (enabled && tenant.isActive));
    final colors = Theme.of(context).colorScheme;
    final locked = busy.value || downloading.value || checkingPlan.value;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: PopScope(
        canPop: !locked,
        child: Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          tenant.name,
                          style: Theme.of(context).textTheme.titleLarge,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'إغلاق',
                        onPressed: locked ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  if (locked) const LinearProgressIndicator(),
                  Flexible(
                    child: SingleChildScrollView(
                      child: AbsorbPointer(
                        absorbing: locked,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 6,
                              children: [
                                for (final e in const {
                                  'pos': 'الكاشير',
                                  'cars': 'عقود السيارات',
                                  'store': 'المتجر',
                                }.entries)
                                  ChoiceChip(
                                    showCheckmark: false,
                                    label: Text(e.value),
                                    selected: m == e.key,
                                    onSelected: (_) => select(e.key),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: colors.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '$status${expiry == null ? '' : '  •  الانتهاء ${date(expiry)}'}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if (!store)
                                    Text(
                                      'الباقة المحفوظة ${oldTier.replaceAll('_MONTHLY', '')}  •  الأجهزة ${oldLimit == -1 ? 'بلا حد' : oldLimit}',
                                    ),
                                  if (!store && remote != null)
                                    Text(
                                      'Supabase · ${remote['tier']} · الأجهزة ${remote['capacity']} · ${remoteDate == null ? '—' : date(remoteDate)}',
                                    ),
                                  if (!store && different)
                                    const Text(
                                      'تختلف البيانات المنشورة عن المحفوظة. راجع الباقة والتاريخ والكود قبل الحفظ.',
                                    ),
                                  if (!store &&
                                      different &&
                                      remoteDate != null &&
                                      remote['pending'] != true &&
                                      remote['active'] ==
                                          (enabled && tenant.isActive))
                                    OutlinedButton(
                                      onPressed: locked
                                          ? null
                                          : () => align(remote),
                                      child: Text(
                                        'اعتماد تاريخ Supabase وباقته • ${date(remoteDate)}',
                                      ),
                                    ),
                                  if (code != null && code.isNotEmpty)
                                    TextButton.icon(
                                      onPressed: () {
                                        Clipboard.setData(
                                          ClipboardData(text: code),
                                        );
                                        info('تم نسخ الكود');
                                      },
                                      icon: const Icon(Icons.copy, size: 18),
                                      label: Text(
                                        code,
                                        textDirection: TextDirection.ltr,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (!store && remote != null && remote['pending'] == true) ...[
                              const SizedBox(height:12),
                              Text('نقل قيد الانتظار من ${remote['tier'].toString().replaceAll('_MONTHLY','')} إلى ${remote['target'].toString().replaceAll('_MONTHLY','')}',
                                style:Theme.of(context).textTheme.titleMedium),
                              if(remote['requestedCapacity'] != null)
                                Text("حد الأجهزة المطلوب ${remote['requestedCapacity']==-1?'بلا حد':remote['requestedCapacity']}"),
                              if(counters?['attention']==true)
                                Text('توقّف النقل قبل الاعتماد. راجع اتصال جهاز النقل ومصدر البيانات والتعارضات عليه. ما زالت الباقة السابقة محفوظة.',style:TextStyle(color:Theme.of(context).colorScheme.error)),
                              if(total>0) ...[
                                Text('آخر تحديث مؤكد من الجهاز • ${counters['at']?.toString().split('.').first ?? ''} UTC'),
                                LinearProgressIndicator(value:(savedCount+matched)/total),
                                Text('نُقل $savedCount • مطابق مسبقاً $matched • المتبقي ${total-savedCount-matched} من $total'),
                              ],
                              if(remote['remaining'] != null && remote['waived']!=true)
                                Text("أجهزة تنتظر الفحص: ${remote['remaining']}"),
                              if(remote['devices'] is List)
                                for(final d in (remote['devices'] as List).whereType<Map>())
                                  ListTile(
                                    contentPadding:EdgeInsets.zero,
                                    leading:Icon(d['ready']==true ? Icons.check_circle : Icons.schedule),
                                    title:Text("رمز الجهاز ${d['label']}"),
                                    subtitle:Text(remote['automatic']==true
                                        ? d['mover']==true ? 'جهاز النقل' : 'لا يحتاج إلى تأكيد'
                                        : d['ready']==true?'تم الفحص':'بانتظار الفحص'),
                                    onTap:remote['automatic']==true && remote['claimed']!=true && d['mover']!=true
                                      ? ()=>chooseMover(d['label']) : null,
                                  ),
                              const SizedBox(height:8),
                              if(remote['automatic']==true)
                                Text(remote['claimed']==true ? 'يتولى الجهاز المحدد النقل. لا يلزم تأكيد من المشترك.' : 'إذا لم يُحدّد جهاز النقل الصحيح تلقائياً، اضغط على رمز الجهاز الذي يحمل البيانات.'),
                              if(remote['automatic']!=true && remote['waived']==true)
                                const Text('تم تجاوز انتظار باقي الأجهزة. يبدأ النقل تلقائياً عند فتح التطبيق على الرئيسية المعروفة. إذا تعذر تحديد المصدر اختر الجهاز الذي يحمل البيانات.')
                              else if(remote['automatic']!=true) ...[
                              if(remote['claimed']!=true && remote['remaining']!=0)
                                OutlinedButton(onPressed:()=>reviewTransfer(waive:true),
                                  child:const Text('المتابعة دون انتظار باقي الأجهزة')),
                              Text('افتح ${pos ? "الكاشير" : "عقود السيارات"} على كل جهاز مفعّل وأكّد جاهزيته. راجع العدد المتبقي في شاشة النقل، ثم أكمل المعاينة والنقل من الجهاز الرئيسي.'),
                              ],
                              const SizedBox(height:8),
                              if(remote['claimed']==true) const Text('تم تحديد جهاز النقل. تُعتمد الباقة تلقائياً بعد التحقق.') else const Text('لن يتغيّر الاشتراك قبل إتمام النقل. إذا أردت تغيير الوجهة أو عدد الأجهزة، ألغِ طلب النقل أولاً بعد التأكد من توقف النسخ.'),
                              const SizedBox(height:12),
                              FilledButton.icon(
                                onPressed:()=>reviewTransfer(),
                                icon:const Icon(Icons.refresh),
                                label:const Text('تحديث حالة النقل'),
                              ),
                              OutlinedButton(
                                onPressed:remote['claimed']==true ? null : ()=>reviewTransfer(cancel:true),
                                child:const Text('إلغاء طلب النقل'),
                              ),
                            ] else ...[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 6,
                              children: [
                                for (final e in {
                                  'extend': enabled ? 'تجديد' : 'تفعيل',
                                  if (valid) 'reduce': 'تقليص المدة',
                                  if (!store) 'plan': 'الباقة والأجهزة',
                                }.entries)
                                  ChoiceChip(
                                    label: Text(e.value),
                                    selected: action.value == e.key,
                                    onSelected: (_) {
                                      if (enabled &&
                                          action.value == 'plan' &&
                                          e.key != 'plan')
                                        select(m);
                                      action.value = e.key;
                                      info('');
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (action.value != 'plan')
                              field(
                                days,
                                action.value == 'reduce'
                                    ? 'الأيام المراد خصمها'
                                    : 'مدة الإضافة بالأيام',
                              ),
                            if (!store &&
                                (action.value == 'plan' || !enabled)) ...[
                              const SizedBox(height: 14),
                              DropdownButtonFormField<String>(
                                key: ValueKey('$m-${tier.value}'),
                                initialValue: tier.value,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'الباقة',
                                  border: OutlineInputBorder(),
                                ),
                                items: [
                                  for (final e in const {
                                    'A': 'A · حفظ محلي',
                                    'B': 'B · شبكة محلية',
                                    'C_MONTHLY': 'C · شبكة ونسخة شهرية',
                                    'D': 'D · مزامنة لحظية',
                                  }.entries)
                                    DropdownMenuItem(
                                      value: e.key,
                                      child: Text(e.value),
                                    ),
                                ],
                                onChanged: (v) {
                                  if (v != null) {
                                    tier.value = v;
                                    excel.value = v == 'D';
                                    branches.value = v == 'D';
                                  }
                                },
                              ),
                              const SizedBox(height: 14),
                              field(devices, 'عدد الأجهزة (-1 بلا حد)'),
                              if (pos)
                                ExpansionTile(
                                  title: const Text('خيارات الكاشير'),
                                  children: [
                                    field(grace, 'أيام السماح'),
                                    if (tier.value != 'A') ...[
                                      CheckboxListTile(
                                        value: excel.value,
                                        onChanged: (v) => excel.value = v!,
                                        title: const Text('Excel'),
                                      ),
                                      CheckboxListTile(
                                        value: branches.value,
                                        onChanged: (v) => branches.value = v!,
                                        title: const Text('فروع متعددة'),
                                      ),
                                    ],
                                  ],
                                ),
                            ],
                            const SizedBox(height: 14),
                            FilledButton(
                              onPressed: () => submit(false),
                              child: Text(
                                action.value == 'plan'
                                    ? 'حفظ الباقة والأجهزة'
                                    : action.value == 'reduce'
                                    ? 'مراجعة التقليص'
                                    : enabled
                                    ? 'مراجعة التجديد'
                                    : 'مراجعة التفعيل',
                              ),
                            ),
                            if (!store)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.cloud_upload_outlined),
                                label: const Text(
                                  'نشر بيانات Firebase لهذا الاشتراك إلى Supabase',
                                ),
                                onPressed: () => submit(true),
                              ),
                            if (pos && !busy.value) ManagerApprovalButton(tenant.id),
                            ],
                            if (!store)
                              TextButton(
                                onPressed: () => download(m),
                                child: Text(
                                  pos
                                      ? 'تنزيل نسخة نقل الكاشير'
                                      : 'تنزيل نسخة نقل العقود',
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (note.value.isNotEmpty)
                    Flexible(
                      child: SingleChildScrollView(
                        child: Text(
                          note.value,
                          style: TextStyle(
                            color: failed.value ? colors.error : colors.primary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
