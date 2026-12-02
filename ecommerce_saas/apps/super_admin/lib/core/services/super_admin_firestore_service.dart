import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_models/shared_models.dart';

class SuperAdminFirestoreService {
  final FirebaseFirestore _db;
  SuperAdminFirestoreService([FirebaseFirestore? firestore]) : _db = firestore ?? FirebaseFirestore.instance;

  Future<void> _requireConnection(Future<void> Function() action) async {
    try {
      await action();
    } on FirebaseException catch (error) {
      if (error.code != 'unavailable' && error.code != 'network-request-failed') rethrow;
      throw StateError('تحتاج هذه العملية إلى اتصال بخادم الاشتراكات. أعد المحاولة بعد عودة الإنترنت.');
    }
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
      final doc=await tx.get(docRef);
      if(doc.exists) {
        tx.update(docRef,{'name':tenant.name,'adminIds':tenant.adminIds});
      } else {
        tx.set(docRef,tenant.toJson());
      }
    });
  });

  Future<void> updateTenant(TenantModel tenant) async {
    await _db.collection('tenants').doc(tenant.id).set(tenant.toJson(), SetOptions(merge: true));
  }

  Future<void> setTenantActiveStatus(String tenantId, bool isActive) async {
    await _db.collection('tenants').doc(tenantId).update({'isActive': isActive});
  }

  Future<void> deleteTenant(String tenantId) async {
    await _db.collection('tenants').doc(tenantId).delete();
  }

  Future<void> activateSubscription(String tenantId, int months, String code) => _requireConnection(() async {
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
      final tenant = TenantModel.fromJson({...snapshot.data()!, 'id':tenantId});
      if (tenant.activationCode == issued && tenant.isStoreEnabled) return;
      final now = DateTime.now().toUtc();
      final previous = tenant.expiryDate;
      final expiry = (previous != null && previous.isAfter(now) ? previous : now)
          .add(Duration(days:months * 30)).toUtc().toIso8601String();
      tx.update(doc, {
        'activationCode':issued, 'isStoreEnabled':true, 'isActive':true,
        'expiryDate':expiry, 'subscriberCount':subscribers,
      });
      tx.set(log, {
        'tenantId':tenantId, 'type':'STORE', 'months':months,
        'expiryDate':expiry, 'timestamp':FieldValue.serverTimestamp(),
      });
    });
  });

  Future<void> activatePosSubscription(String tenantId, int months, String code) => _requireConnection(() async {
    final issued=code.trim().toUpperCase();
    if(months<=0 || issued.isEmpty)throw ArgumentError('مدة التفعيل أو الكود غير صالح');
    final doc=_db.collection('tenants').doc(tenantId);
    final log=_db.collection('activation_logs').doc();
    await _db.runTransaction((tx) async{
      final snapshot=await tx.get(doc);
      if(!snapshot.exists)throw StateError('المتجر غير موجود');
      final tenant=TenantModel.fromJson({...snapshot.data()!,'id':tenantId});
      if(tenant.posActivationCode==issued && tenant.isPosEnabled)return;
      final now=DateTime.now().toUtc();
      final previous=tenant.posExpiryDate;
      final expiry=(previous!=null && previous.isAfter(now)?previous:now).add(Duration(days:months*30)).toUtc().toIso8601String();
      tx.update(doc,{'isActive':true,'isPosEnabled':true,'posActivationCode':issued,'posExpiryDate':expiry});
      tx.set(log,{'tenantId':tenantId,'type':'POS','expiryDate':expiry,'months':months,'timestamp':FieldValue.serverTimestamp()});
    });
  });

  Future<void> activateCarsModule(String tenantId,String code,int daysToAdd,{String? tier}) =>
      _requireConnection(() async {
        final issued = code.trim().toUpperCase();
        if(daysToAdd<=0 || issued.isEmpty) throw ArgumentError('تحقق من مدة الاشتراك والكود');
        final doc=_db.collection('tenants').doc(tenantId);
        final log=_db.collection('activation_logs').doc();
        await _db.runTransaction((tx) async {
          final record=await tx.get(doc);
          if(!record.exists) throw StateError('المعرض غير موجود');
          final tenant=TenantModel.fromJson({...record.data()!,'id':tenantId});
          final nextTier=tier ?? tenant.carsTier;
          final same=tenant.carsActivationCode==issued && tenant.isCarsEnabled;
          if(same) { tx.update(doc,{'carsTier':nextTier}); return; }
          final now=DateTime.now().toUtc();
          final previous=tenant.carsExpiryDate;
          final expiry=(previous!=null && previous.isAfter(now)?previous:now).add(Duration(days:daysToAdd)).toIso8601String();
          tx.update(doc,{'isActive':true,'isCarsEnabled':true,'carsTier':nextTier,'carsActivationCode':issued,'carsExpiryDate':expiry});
          tx.set(log,{'tenantId':tenantId,'type':'CARS','expiryDate':expiry,'days':daysToAdd,'timestamp':FieldValue.serverTimestamp()});
        });
      });

  Future<int> getTenantSubscriberCount(String tenantId) async {
    try {
      // Use count() for efficiency
      final snapshot = await _db.collection('users')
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
        await _db.collection('tenants').doc(tenantId).update({'subscriberCount': count});
      }
      print('DEBUG SUPER_ADMIN: All subscriber counts refreshed.');
    } catch (e) {
      print('Error refreshing counts: $e');
    }
  }

  // --- App Updates Management ---
  Stream<List<AppUpdateModel>> getAppUpdates() {
    return _db.collection('app_updates').snapshots().map((snapshot) {
      return snapshot.docs.map((doc) => AppUpdateModel.fromJson(doc.data())).toList();
    });
  }

  Future<void> saveAppUpdate(AppUpdateModel update) async {
    await _db.collection('app_updates').doc(update.id).set(update.toJson());
  }

  // --- Global Settings ---
  Stream<Map<String, dynamic>> getGlobalSettings() {
    return _db.collection('settings').doc('global').snapshots().map((doc) => doc.data() ?? {});
  }

  Future<void> updateGlobalSettings(Map<String, dynamic> settings) async {
    await _db.collection('settings').doc('global').set(settings, SetOptions(merge: true));
  }

  Future<void> enableIssuedPosCode(String tenantId,String issued) async {
    final doc=_db.collection('tenants').doc(tenantId);
    await _db.runTransaction((tx) async{
      final snapshot=await tx.get(doc);
      if(!snapshot.exists)throw StateError('المتجر غير موجود');
      final tenant=TenantModel.fromJson({...snapshot.data()!,'id':tenantId});
      if(!tenant.isActive || issued.trim().isEmpty || tenant.posActivationCode!=issued || tenant.posExpiryDate?.isAfter(DateTime.now())!=true)throw StateError('لا يوجد كود سارٍ قابل للتفعيل');
      tx.update(doc,{'isPosEnabled':true});
    });
  }
  Future<void> activatePosPermanently(String tenantId, String code) async {
    await _db.collection('tenants').doc(tenantId).update({
      'isPosEnabled': true,
      'posActivationCode': code,
      'posExpiryDate': null, // null means permanent
    });
    
    await _db.collection('tenants').doc(tenantId).collection('activation_logs').add({
      'date': FieldValue.serverTimestamp(),
      'type': 'POS_PERMANENT_ACTIVATION',
    });
  }

  Future<void> permanentlyActivateCars(String tenantId, String code) =>
      _requireConnection(() async {
        final issued = code.trim().toUpperCase();
        if (issued.isEmpty) throw ArgumentError('كود السيارات فارغ');
        final tenant = _db.collection('tenants').doc(tenantId);
        final log = _db.collection('activation_logs').doc();
        await _db.runTransaction((tx) async {
          final record = (await tx.get(tenant)).data();
          if (record == null) throw StateError('المعرض غير موجود');
          if (record['isCarsEnabled'] == true && record['carsExpiryDate'] == null &&
              record['carsActivationCode'] == issued) return;
          tx.update(tenant, {'isCarsEnabled':true, 'carsExpiryDate':null, 'carsActivationCode':issued});
          tx.set(log, {'tenantId':tenantId, 'expiryDate':'PERMANENT',
            'timestamp': FieldValue.serverTimestamp(), 'type':'CARS_PERMANENT_ACTIVATION'});
        });
      });

  Future<void> activateStorePermanently(String tenantId, String code) async {
    await _db.collection('tenants').doc(tenantId).update({
      'isStoreEnabled': true,
      'activationCode': code,
      'expiryDate': null, // null means permanent
    });

    await _db.collection('tenants').doc(tenantId).collection('activation_logs').add({
      'date': FieldValue.serverTimestamp(),
      'type': 'STORE_PERMANENT_ACTIVATION',
      'code': code,
    });
  }
}
