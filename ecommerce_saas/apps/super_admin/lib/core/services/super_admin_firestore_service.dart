import 'package:gd_health/gd_health.dart';
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_models/shared_models.dart';

import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:gd_lan/device_seat.dart';

typedef PlanStatus = Map<String, dynamic>;

class LicenseGateway {
  Future<String> token() async {
    final t = await FirebaseAuth.instance.currentUser?.getIdToken();
    if (t == null) throw StateError('يلزم اعتماد سوبر أدمن');
    return t;
  }

  Future<PlanStatus> status(String id, String module) async =>
      DeviceSeat.transfer(id, module, {
        'op': 'status',
      }, ownerToken: await token());

  Future<PlanStatus> manage(String shop, String module, PlanStatus input) async =>
      DeviceSeat.transfer(shop, module, input, ownerToken: await token());

  Future<void> checkPersonnel(String shop) async {
    try {
      final result = await DeviceSeat.staff(shop, {'op': 'preflight'}, ownerToken: await token());
      if (result['available'] == true) return;
    } catch (_) {
      // A failed check must never submit a transfer.
    }
    throw StateError('تعذّر التحقق من خدمة الموظفين والدوام. تأكد من اتصال سوبر أدمن وصلاحيته ثم أعد المحاولة. لم يُفتح طلب نقل.');
  }

  Future<PlanStatus> beginTransfer(String shop, String module, String current,
      String target, int limit) async {
    if (module == 'pos' && current != target && (current == 'D' || target == 'D')) {
      await checkPersonnel(shop);
    }
    return manage(shop, module, {'op':'begin','target':target,'capacity':limit,'automatic':true});
  }

  Future<PlanStatus> waiveWaiting(String shop,String module,PlanStatus shown) async {
    final id=shown['id'];
    if (shown['pending']!=true || id is! String || id.isEmpty || shown['claimed']==true) {
      throw StateError('حدّث حالة الطلب قبل المتابعة');
    }
    try {
      await manage(shop,module,{'op':'waive','id':id,'confirmed':true,'automatic':true});
    } catch (_) {
      // A lost acknowledgement is checked below, never resubmitted.
    }
    final check=await status(shop,module);
    if(check['pending']!=true || check['id']!=id || check['waived']!=true) {
      throw StateError('تعذّر تأكيد تجاوز الانتظار. حدّث حالة الطلب.');
    }
    return check;
  }

  // Cancel only the exact request shown in the confirmation. Do not replace a
  // newer request or re-issue begin when its response may have been lost.
  Future<PlanStatus> cancelTransfer(String shop, String module, PlanStatus shown) async {
    final id = shown['id'];
    if (shown['pending'] != true || id is! String || id.isEmpty) {
      throw StateError('لا يوجد طلب نقل محدّد');
    }
    final latest = await status(shop, module);
    if (latest['pending'] == false) return latest;
    if (latest['pending'] != true || latest['id'] != id ||
        latest['target'] != shown['target'] || latest['tier'] != shown['tier']) {
      throw StateError('تغيّر طلب النقل. حدّث الحالة قبل الإلغاء');
    }
    if (latest['claimed'] == true || latest['selected'] == true) {
      throw StateError('بدأت المعاينة على جهاز محدد. راجع النقل على ذلك الجهاز أولاً');
    }
    try {
      await manage(shop, module, {'op':'cancel','id':id});
    } catch (_) {
      // The server may have committed before the response was lost.
      final check = await status(shop, module);
      if (check['pending'] != false) rethrow;
      return check;
    }
    final result = await status(shop, module);
    if(result['pending'] != false) throw StateError('لم يتأكد إلغاء الطلب. حدّث الحالة');
    return result;
  }

  static PlanStatus plan(TenantModel shop, String key) {
    final car = key == 'cars';
    return {
      'tier': car
          ? TenantModel.subscriptionTier(shop.carsTier)
          : shop.effectivePosTier,
      'capacity': car ? shop.carsDeviceLimit : shop.posDeviceLimit,
      'active': shop.isActive && (car ? shop.isCarsEnabled : shop.isPosEnabled),
      'expiry': (car ? shop.carsExpiryDate : shop.posExpiryDate)
          ?.toUtc()
          .toIso8601String(),
      'code': car ? shop.carsActivationCode : shop.posActivationCode,
    };
  }

  static String digest(PlanStatus p) =>
      sha256.convert(utf8.encode(jsonEncode(p))).toString();
  static DateTime? expiry(PlanStatus p) =>
      DateTime.tryParse(p['expiry']?.toString() ?? '')?.toUtc();
  static bool matches(PlanStatus a, PlanStatus b) =>
      a['tier'] == b['tier'] &&
      a['capacity'] == b['capacity'] &&
      a['active'] == b['active'] &&
      expiry(a) == expiry(b) &&
      b['pending'] != true;
  Future<void> send(String id, String key, PlanStatus p) async {
    await DeviceSeat.configure(
      token: await token(),
      tenant: id,
      module: key,
      tier: p['tier'],
      capacity: p['capacity'],
      active: p['active'],
      code: p['code'],
      expiry: expiry(p),
    );
  }

  Future<PlanStatus> publish(String id, String key, PlanStatus p) async {
    if (p['active'] && ((p['code'] ?? '').isEmpty || p['expiry'] == null))
      throw StateError('أصدر الكود وحدّد المدة أولاً');
    PlanStatus? current;
    try {
      current = await status(id, key);
    } catch (e) {
      if (!e.toString().contains('unpublished')) rethrow;
    }
    if (current != null &&
        (current['pending'] == true ||
            current['tier'] != null && current['tier'] != p['tier']))
      throw StateError('أكمل نقل الباقة أولاً');
    await send(id, key, p);
    final confirmed = await status(id, key);
    if (!matches(p, confirmed))
      throw StateError('لم يتأكد تطابق الاشتراك مع Supabase');
    return confirmed;
  }
}

class SyncPending implements Exception {
  @override
  String toString() =>
      'حُفظ التعديل في Firebase. المزامنة معلّقة وستُعاد تلقائياً. لا تكرّر التجديد.';
}

class SuperAdminFirestoreService {
  final FirebaseFirestore _db;
  final LicenseGateway? gateway;
  SuperAdminFirestoreService([FirebaseFirestore? firestore, this.gateway])
    : _db = firestore ?? FirebaseFirestore.instance;
  Timer? _timer;
  void start() {
    unawaited(retryPending());
    _timer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(retryPending()),
    );
  }

  void dispose() => _timer?.cancel();
  static const _prefix = 'admin.license.v1.';
  String _key(String id, String m) => '$_prefix$m.$id';
  bool _working = false;
  final _sending = <String>{};
  Future<void> retryPending() async {
    if (_working || gateway == null) return;
    _working = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
        final suffix = k.substring(_prefix.length);
        final dot = suffix.indexOf('.');
        if (dot < 1) continue;
        try {
          await _flush(suffix.substring(dot + 1), suffix.substring(0, dot));
        } catch (_) {
          /* retry absolute state on next tick */
        }
      }
    } finally {
      _working = false;
    }
  }

  // Persist only a fingerprint. Never replay an old code, a duration, or a superseded plan.
  Future<void> _queue(TenantModel shop, String m, {String? target}) async {
    final prefs = await SharedPreferences.getInstance();
    final hash = LicenseGateway.digest(LicenseGateway.plan(shop, m));
    if (!await prefs.setString(
      _key(shop.id, m),
      target == null ? hash : '$hash:$target',
    ))
      throw StateError('تعذر حفظ طلب المزامنة');
  }

  Future<void> trackTransfer(TenantModel shop, String m, String target) =>
      _queue(shop, m, target: target);
  Future<void> reconcileTransfer(String id, String module) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_key(id, module))?.contains(':') == true) {
      await _flush(id, module);
    }
  }

  Future<void> _flush(String id, String m) async {
    final k = _key(id, m);
    if (!_sending.add(k)) {
      Health.record('save');
      throw SyncPending();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final item = prefs.getString(k);
      if (item == null) return;
      final shop = await readTenantForLicensing(id);
      final p = LicenseGateway.plan(shop, m);
      if (item.split(':').first == LicenseGateway.digest(p)) {
        if (item.contains(':')) {
          final state = await gateway!.status(id, m);
          if (state['pending'] == true) return;
          if (state['tier'] == item.split(':').last) {
            if (LicenseGateway.expiry(state) != LicenseGateway.expiry(p) ||
                state['active'] != p['active']) {
              Health.record('save');
              throw SyncPending();
            }
            await _mirror(shop, m, state);
          }
        } else {
          await gateway!.publish(id, m, p);
        }
      }
      if (prefs.getString(k) == item) await prefs.remove(k);
    } finally {
      _sending.remove(k);
    }
  }

  Future<void> _sync(
    TenantModel before,
    TenantModel after, {
    String? force,
  }) async {
    if (gateway == null) return;
    final keys = <String>[];
    for (final m in ['pos', 'cars']) {
      final p = LicenseGateway.plan(after, m);
      if ((force == m ||
              LicenseGateway.digest(p) !=
                  LicenseGateway.digest(LicenseGateway.plan(before, m))) &&
          p['code'] != null &&
          p['expiry'] != null) {
        await _queue(after, m);
        keys.add(m);
      }
    }
    await Future.wait(keys.map((m) => _flush(after.id, m)));
  }

  Future<void> align(TenantModel before, String m, PlanStatus expected) async {
    final state = await gateway!.status(before.id, m);
    if (!LicenseGateway.matches(expected, state) ||
        state['pending'] == true ||
        LicenseGateway.expiry(state) == null ||
        state['active'] != LicenseGateway.plan(before, m)['active'])
      throw StateError('تغيّر الاشتراك، حدّث الشاشة');
    await _mirror(before, m, state);
    final current = await readTenantForLicensing(before.id);
    if (!LicenseGateway.matches(
      LicenseGateway.plan(current, m),
      await gateway!.status(before.id, m),
    ))
      throw StateError('راجع الاشتراك بعد التحديث');
  }

  Future<void> _mirror(TenantModel before, String m, PlanStatus state) async {
    if (!['pos', 'cars'].contains(m)) throw ArgumentError();
    final doc = _db.collection('tenants').doc(before.id);
    final log = _db.collection('activation_logs').doc();
    await _db.runTransaction((tx) async {
      final snap = await tx.get(doc);
      final now = TenantModel.fromJson({...snap.data()!, 'id': before.id});
      if (LicenseGateway.digest(LicenseGateway.plan(now, m)) !=
          LicenseGateway.digest(LicenseGateway.plan(before, m)))
        throw StateError('تغيّر الاشتراك أثناء التعديل');
      final expiry = LicenseGateway.expiry(state)!.toIso8601String();
      final tier = state['tier'];
      tx.update(doc, {
        '${m}ExpiryDate': expiry,
        '${m}Tier': tier,
        '${m}DeviceLimit': state['capacity'],
        if (m == 'pos' && tier != now.effectivePosTier) ...{
          'posLanSyncEnabled': tier != 'A',
          'posCloudBackupEnabled': tier == 'D',
          'posRemoteDashEnabled': tier == 'D',
          'posVideoGenEnabled': tier == 'D',
        },
      });
      tx.set(log, {
        'tenantId': before.id,
        'type': m.toUpperCase(),
        'days': 0,
        'expiryDate': expiry,
        'timestamp': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> _requireConnection(Future<void> Function() action) async {
    try {
      await action();
    } on FirebaseException catch (error) {
      if (error.code != 'unavailable' && error.code != 'network-request-failed')
        rethrow;
      throw StateError(
        'تحتاج هذه العملية إلى اتصال بخادم الاشتراكات. أعد المحاولة بعد عودة الإنترنت.',
      );
    }
  }

  Future<TenantModel> readTenantForLicensing(String id) async {
    final doc = await _db
        .collection('tenants')
        .doc(id)
        .get(const GetOptions(source: Source.server));
    if (!doc.exists) throw StateError('لم يُعثر على الاشتراك');
    return TenantModel.fromJson({...doc.data()!, 'id': id});
  }

  // --- Tenants Management ---
  Stream<List<TenantModel>> getTenants() {
    return _db.collection('tenants').snapshots().map((snapshot) {
      print('DEBUG SUPER_ADMIN: Fetched ${snapshot.docs.length} tenant docs');
      final tenants = <TenantModel>[];
      for (var doc in snapshot.docs) {
        try {
          final data = doc.data();
          data['id'] = doc.id;
          print('DEBUG SUPER_ADMIN: Parsing tenant ${doc.id}');
          final tenant = TenantModel.fromJson(data);
          tenants.add(tenant);
        } catch (e) {
          print('DEBUG SUPER_ADMIN: FAILED to parse tenant ${doc.id}: $e');
        }
      }
      return tenants;
    });
  }

  Future<void> addTenant(TenantModel tenant) => _requireConnection(() async {
    final docRef = _db.collection('tenants').doc(tenant.id);
    await _db.runTransaction((tx) async {
      final doc = await tx.get(docRef);
      if (doc.exists) {
        throw StateError('المعرّف مستخدم بالفعل. اختر معرّفاً مختلفاً.');
      } else {
        tx.set(docRef, tenant.toJson());
      }
    });
  });

  Future<void> updateTenant(TenantModel tenant, TenantModel original) async {
    final values = tenant.toJson(), prior = original.toJson();
    await _edit(tenant.id, {
      for (final k in values.keys)
        if (k != 'adminIds' &&
            values[k] != prior[k] &&
            jsonEncode(values[k]) != jsonEncode(prior[k]))
          k: values[k],
    }, original);
  }

  Future<void> setTenantActiveStatus(String id, bool active) =>
      _edit(id, {'isActive': active}, null);
  Future<void> _edit(String id, PlanStatus patch, TenantModel? original) async {
    if (patch.isEmpty) return;
    final doc = _db.collection('tenants').doc(id);
    late TenantModel before, after;
    await _db.runTransaction((tx) async {
      final snap = await tx.get(doc);
      final data = {...snap.data()!, 'id': id};
      before = TenantModel.fromJson(data);
      if (original != null &&
          patch.keys.any(
            (k) =>
                jsonEncode(original.toJson()[k]) !=
                jsonEncode(before.toJson()[k]),
          ))
        throw StateError('تغيّرت البيانات. افتح الشاشة مرة أخرى.');
      after = TenantModel.fromJson({...data, ...patch});
      tx.update(doc, patch);
    });
    try {
      await _sync(before, after);
    } catch (_) {
      {
        Health.record('save');
        throw SyncPending();
      }
    }
  }

  Future<void> deleteTenant(String id) async {
    await setTenantActiveStatus(id, false);
    final shop = await readTenantForLicensing(id);
    if (gateway != null)
      for (final m in ['pos', 'cars']) {
        final p = LicenseGateway.plan(shop, m);
        if (p['code'] != null && p['expiry'] != null)
          await gateway!.publish(id, m, p);
      }
    await _db.collection('tenants').doc(id).delete();
  }

  Future<void> activateSubscription(String tenantId, int months, String code) =>
      _requireConnection(() async {
        final issued = code.trim().toUpperCase();
        if (months <= 0 || issued.isEmpty) {
          throw ArgumentError('مدة التفعيل أو الكود غير صالح');
        }
        final subscribers = await getTenantSubscriberCount(tenantId);
        final doc = _db.collection('tenants').doc(tenantId);
        final log = _db.collection('activation_logs').doc();
        await _db.runTransaction((tx) async {
          final snapshot = await tx.get(doc);
          if (!snapshot.exists) throw StateError('المتجر غير موجود');
          final tenant = TenantModel.fromJson({
            ...snapshot.data()!,
            'id': tenantId,
          });
          if (tenant.activationCode == issued && tenant.isStoreEnabled) return;
          final now = DateTime.now().toUtc();
          final previous = tenant.expiryDate;
          final expiry =
              (previous != null && previous.isAfter(now) ? previous : now)
                  .add(Duration(days: months * 30))
                  .toUtc()
                  .toIso8601String();
          tx.update(doc, {
            'activationCode': issued,
            'isStoreEnabled': true,
            'isActive': true,
            'expiryDate': expiry,
            'subscriberCount': subscribers,
          });
          tx.set(log, {
            'tenantId': tenantId,
            'type': 'STORE',
            'months': months,
            'expiryDate': expiry,
            'timestamp': FieldValue.serverTimestamp(),
          });
        });
      });

  Future<void> activatePosSubscription(
    String tenantId,
    int months,
    String code,
  ) => _requireConnection(() async {
    final issued = code.trim().toUpperCase();
    if (months <= 0 || issued.isEmpty)
      throw ArgumentError('مدة التفعيل أو الكود غير صالح');
    final doc = _db.collection('tenants').doc(tenantId);
    final log = _db.collection('activation_logs').doc();
    await _db.runTransaction((tx) async {
      final snapshot = await tx.get(doc);
      if (!snapshot.exists) throw StateError('المتجر غير موجود');
      final tenant = TenantModel.fromJson({
        ...snapshot.data()!,
        'id': tenantId,
      });
      if (tenant.posActivationCode == issued && tenant.isPosEnabled) return;
      final now = DateTime.now().toUtc();
      final previous = tenant.posExpiryDate;
      final expiry =
          (previous != null && previous.isAfter(now) ? previous : now)
              .add(Duration(days: months * 30))
              .toUtc()
              .toIso8601String();
      tx.update(doc, {
        'isActive': true,
        'isPosEnabled': true,
        'posActivationCode': issued,
        'posExpiryDate': expiry,
      });
      tx.set(log, {
        'tenantId': tenantId,
        'type': 'POS',
        'expiryDate': expiry,
        'months': months,
        'timestamp': FieldValue.serverTimestamp(),
      });
    });
  });

  Future<void> updateCarsPlan(String tenantId, String tier, int limit) =>
      _requireConnection(() async {
        if (limit != -1 && limit < 1)
          throw ArgumentError('حد الأجهزة غير صالح');
        await _db.collection('tenants').doc(tenantId).update({
          'carsTier': TenantModel.subscriptionTier(tier),
          'carsDeviceLimit': limit,
        });
      });

  Future<void> activateCarsModule(
    String tenantId,
    String code,
    int daysToAdd, {
    String? tier,
    int? deviceLimit,
  }) => _requireConnection(() async {
    final issued = code.trim().toUpperCase();
    if (daysToAdd <= 0 || issued.isEmpty)
      throw ArgumentError('تحقق من مدة الاشتراك والكود');
    final doc = _db.collection('tenants').doc(tenantId);
    final log = _db.collection('activation_logs').doc();
    await _db.runTransaction((tx) async {
      final record = await tx.get(doc);
      if (!record.exists) throw StateError('المعرض غير موجود');
      final tenant = TenantModel.fromJson({...record.data()!, 'id': tenantId});
      final nextTier = TenantModel.subscriptionTier(tier ?? tenant.carsTier);
      final limit = deviceLimit ?? tenant.carsDeviceLimit;
      if (limit != -1 && limit < 1) throw ArgumentError('حد الأجهزة غير صالح');
      final same = tenant.carsActivationCode == issued && tenant.isCarsEnabled;
      if (same && tenant.carsExpiryDate != null) {
        tx.update(doc, {'carsTier': nextTier, 'carsDeviceLimit': limit});
        return;
      }
      final now = DateTime.now().toUtc();
      final previous = tenant.carsExpiryDate;
      final expiry =
          (previous != null && previous.isAfter(now) ? previous : now)
              .add(Duration(days: daysToAdd))
              .toIso8601String();
      tx.update(doc, {
        'isActive': true,
        'isCarsEnabled': true,
        'carsTier': nextTier,
        'carsDeviceLimit': limit,
        'carsActivationCode': issued,
        'carsExpiryDate': expiry,
      });
      tx.set(log, {
        'tenantId': tenantId,
        'type': 'CARS',
        'expiryDate': expiry,
        'days': daysToAdd,
        'timestamp': FieldValue.serverTimestamp(),
      });
    });
  });

  Future<int> getTenantSubscriberCount(String tenantId) async {
    try {
      // Use count() for efficiency
      final snapshot = await _db
          .collection('users')
          .where('tenantId', isEqualTo: tenantId)
          .count()
          .get();
      return snapshot.count ?? 0;
    } catch (e) {
      print('Warning: Failed to get subscriber count for $tenantId: $e');
      return 0;
    }
  }

  // Update all tenants with their subscriber counts
  Future<void> refreshSubscriberCounts() async {
    try {
      final tenants = await _db.collection('tenants').get();
      for (var doc in tenants.docs) {
        final tenantId = doc.id;
        final count = await getTenantSubscriberCount(tenantId);
        await _db.collection('tenants').doc(tenantId).update({
          'subscriberCount': count,
        });
      }
      print('DEBUG SUPER_ADMIN: All subscriber counts refreshed.');
    } catch (e) {
      print('Error refreshing counts: $e');
    }
  }

  // --- App Updates Management ---
  Stream<List<AppUpdateModel>> getAppUpdates() {
    return _db.collection('app_updates').snapshots().map((snapshot) {
      return snapshot.docs
          .map((doc) => AppUpdateModel.fromJson(doc.data()))
          .toList();
    });
  }

  Future<void> saveAppUpdate(AppUpdateModel update) async {
    await _db.collection('app_updates').doc(update.id).set(update.toJson());
  }

  // --- Global Settings ---
  Stream<Map<String, dynamic>> getGlobalSettings() {
    return _db
        .collection('settings')
        .doc('global')
        .snapshots()
        .map((doc) => doc.data() ?? {});
  }

  Future<void> updateGlobalSettings(Map<String, dynamic> settings) async {
    await _db
        .collection('settings')
        .doc('global')
        .set(settings, SetOptions(merge: true));
  }

  Future<void> enableIssuedPosCode(String tenantId, String issued) async {
    final doc = _db.collection('tenants').doc(tenantId);
    await _db.runTransaction((tx) async {
      final snapshot = await tx.get(doc);
      if (!snapshot.exists) throw StateError('المتجر غير موجود');
      final tenant = TenantModel.fromJson({
        ...snapshot.data()!,
        'id': tenantId,
      });
      if (!tenant.isActive ||
          issued.trim().isEmpty ||
          tenant.posActivationCode != issued ||
          tenant.posExpiryDate?.isAfter(DateTime.now()) != true)
        throw StateError('لا يوجد كود سارٍ قابل للتفعيل');
      tx.update(doc, {'isPosEnabled': true});
    });
  }

  Future<void> activatePosPermanently(String tenantId, String code) async {
    await _db.collection('tenants').doc(tenantId).update({
      'isPosEnabled': true,
      'posActivationCode': code,
      'posExpiryDate': null, // null means permanent
    });

    await _db
        .collection('tenants')
        .doc(tenantId)
        .collection('activation_logs')
        .add({
          'date': FieldValue.serverTimestamp(),
          'type': 'POS_PERMANENT_ACTIVATION',
        });
  }

  Future<void> changeSubscription(
    TenantModel before,
    String module, {
    required String tier,
    required int limit,
    required int delta,
    String? newCode,
    required bool excel,
    required bool branches,
    required int grace,
  }) => _requireConnection(() async {
    if (!['pos', 'cars', 'store'].contains(module) ||
        !['A', 'B', 'C_MONTHLY', 'D'].contains(tier) ||
        (limit < 1 && limit != -1) ||
        delta.abs() > 36500 ||
        grace < 0)
      throw ArgumentError('راجع بيانات الاشتراك');
    final doc = _db.collection('tenants').doc(before.id);
    final log = _db.collection('activation_logs').doc();
    final cars = module == 'cars', pos = module == 'pos';
    final key = cars
        ? 'carsExpiryDate'
        : pos
        ? 'posExpiryDate'
        : 'expiryDate';
    final codeKey = cars
        ? 'carsActivationCode'
        : pos
        ? 'posActivationCode'
        : 'activationCode';
    final enabled = cars
        ? 'isCarsEnabled'
        : pos
        ? 'isPosEnabled'
        : 'isStoreEnabled';
    late TenantModel updated;
    final prior = before.toJson();
    final now = DateTime.now().toUtc();
    await _db.runTransaction((tx) async {
      final record = await tx.get(doc);
      if (!record.exists) throw StateError('المتجر غير موجود');
      final current = TenantModel.fromJson({
        ...record.data()!,
        'id': before.id,
      });
      final latest = current.toJson();
      for (final field in [
        'isActive',
        key,
        codeKey,
        enabled,
        if (pos || cars) ...['${module}Tier', '${module}DeviceLimit'],
        if (pos) ...[
          'posExcelEnabled',
          'posMultiBranchEnabled',
          'posGraceDays',
        ],
      ]) {
        if (prior[field] != latest[field])
          throw StateError(
            'تغيّر الاشتراك. أعد فتح الشاشة لمراجعة أحدث البيانات.',
          );
      }
      final previous =
          (cars
                  ? current.carsExpiryDate
                  : pos
                  ? current.posExpiryDate
                  : current.expiryDate)
              ?.toUtc();
      final issued = newCode ?? latest[codeKey] as String?;
      if (delta != 0 && (issued == null || issued.trim().isEmpty))
        throw StateError('رمز التفعيل مفقود');
      if (delta < 0 &&
          (previous == null ||
              !previous.isAfter(now) ||
              latest[enabled] != true))
        throw StateError('لا يوجد اشتراك سارٍ لتقليصه');
      final end = delta == 0
          ? previous
          : (previous != null && previous.isAfter(now) ? previous : now).add(
              Duration(days: delta),
            );
      if (delta < 0 && !end!.isAfter(now))
        throw StateError('التقليص يجعل تاريخ الانتهاء في الماضي');
      if (delta == 0 && !pos && !cars) throw ArgumentError('اختر مدة');
      final patch = <String, dynamic>{
        if (delta != 0) ...{
          key: end!.toIso8601String(),
          if (delta > 0) ...{'isActive': true, enabled: true, codeKey: issued},
        },
        if (pos || cars) ...{
          '${module}Tier': tier,
          '${module}DeviceLimit': limit,
        },
        if (pos) ...{
          'posGraceDays': grace,
          'posExcelEnabled': tier != 'A' && excel,
          'posMultiBranchEnabled': tier != 'A' && branches,
          'posLanSyncEnabled': tier != 'A',
          'posCloudBackupEnabled': tier == 'D',
          'posRemoteDashEnabled': tier == 'D',
          'posVideoGenEnabled': tier == 'D',
        },
      };
      updated = TenantModel.fromJson({
        ...record.data()!,
        ...patch,
        'id': before.id,
      });
      tx.update(doc, patch);
      tx.set(log, {
        'tenantId': before.id,
        'type': module.toUpperCase(),
        'days': delta,
        'expiryDate': end?.toIso8601String(),
        'timestamp': FieldValue.serverTimestamp(),
      });
    });
    try {
      await _sync(before, updated, force: module);
    } catch (_) {
      {
        Health.record('save');
        throw SyncPending();
      }
    }
  });

  Future<void> activateStorePermanently(String tenantId, String code) async {
    await _db.collection('tenants').doc(tenantId).update({
      'isStoreEnabled': true,
      'activationCode': code,
      'expiryDate': null, // null means permanent
    });

    await _db
        .collection('tenants')
        .doc(tenantId)
        .collection('activation_logs')
        .add({
          'date': FieldValue.serverTimestamp(),
          'type': 'STORE_PERMANENT_ACTIVATION',
          'code': code,
        });
  }
}
