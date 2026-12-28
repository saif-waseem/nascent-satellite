import 'package:gd_lan/transfer.dart';
import '../../../../core/models/sync_queue_item.dart';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:gd_lan/gd_lan.dart';
import 'dart:async';
import '../../../../core/providers/tenant_provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../../core/services/local_db_service.dart';
import '../../../../core/services/cars_supabase_service.dart';

final carsSupabaseServiceProvider = Provider((ref) => CarsSupabaseService());

final carContractsRepositoryProvider = Provider((ref) => CarContractsRepository(ref));

final carContractsStreamProvider = StreamProvider.autoDispose.family<List<CarContractModel>, String>((ref, tenantId) {
  final repo = ref.watch(carContractsRepositoryProvider);
  final tenant=ref.watch(tenantProvider).value;
  if(tenant==null || tenant.id!=tenantId || !tenant.hasActiveCarsSubscription) return Stream.value([]);
  if (tenant.effectiveCarsTier == 'D') {
    repo._syncFromSupabase(tenantId);
    final subscription=repo._syncFromFirestore(tenantId);
    ref.onDispose(()=>subscription?.cancel());
  }
  return repo.watchContracts(tenantId);
});

class CarTransfer extends TransferData{
  final CarContractsRepository repo;
  final String tenant,tier;
  CarTransfer(this.repo,this.tenant,this.tier);
  CollectionReference<Map<String,dynamic>> get remote=>FirebaseFirestore.instance.collection('tenants').doc(tenant).collection('car_contracts');
  @override Future<void> checkPending()async{
    if(LocalDbService.getBox<SyncQueueItem>('sync_queue').isNotEmpty)throw StateError('توجد عمليات معلّقة');
    if(tier=='D')await FirebaseFirestore.instance.waitForPendingWrites().timeout(const Duration(seconds:20));
  }
  @override Future<Rows> read(bool cloud)async{
    final contracts=cloud?await Future.wait((await remote.where('tenantId',isEqualTo:tenant).get(const GetOptions(source:Source.server))).docs.map((doc)=>repo._fromRemote({...doc.data(),'id':doc.id}))):repo.getLocalContracts(tenant);
    final rows=<RecordMap>[];
    for(final c in contracts){
      if(c.tenantId!=tenant)throw StateError('عقد من متجر آخر');
      rows.add({'collection':'contracts','id':c.id,'body':await repo._encodeContract(c)});
    }
    return rows;
  }
  @override Future<void> save(Rows rows,bool cloud,{void Function(int,int)? report})async{
    final todo=<String,RecordMap>{};
    for(final row in rows){
      final id=row['id'] as String;
      if(row['collection']!='contracts'||row['body']['tenantId']!=tenant||row['body']['id']!=id||todo.containsKey(id))throw StateError('عقد غير مطابق');
      todo[id]=row;
    }
    for(final old in await read(cloud)){
      if(canonical(todo.remove(old['id']))!=canonical(old))throw StateError('تعارض في عقد ${old['id']}');
    }
    final matched=rows.length-todo.length;
    var written=0;
    report?.call(0,matched);
    for(final r in todo.values){
      final c=await repo._decodeContract(r['body']);
      if(cloud){
        await FirebaseFirestore.instance.runTransaction((t)async{
          final doc=remote.doc(c.id);
          if((await t.get(doc)).exists)throw StateError('تغيّر العقد أثناء النقل');
          final data=Map<String,dynamic>.from(r['body']);
          if(utf8.encode(jsonEncode(data)).length>950000)throw StateError('صور العقد كبيرة للحفظ السحابي. بقي الاشتراك الحالي');
          t.set(doc,data);
        });
      }else{
        if(repo._box.containsKey(c.id))throw StateError('معرف عقد مكرر');
        await repo._box.put(c.id,c);
      }
      report?.call(++written,matched);
    }
    if(!cloud)await repo._box.flush();
  }
}

class CarContractsRepository {
  final Ref _ref;
  CarContractsRepository(this._ref);

  Box<CarContractModel> get _box => LocalDbService.getBox<CarContractModel>('car_contracts');
  CarsSupabaseService get _supabase => _ref.read(carsSupabaseServiceProvider);

  Future<Map<String,dynamic>> _encodeContract(CarContractModel contract) async {
    final data=contract.toJson();
    for(final field in ['sellerPhotoUrl','buyerPhotoUrl']){
      final path=data.remove(field);
      if(path is String && path.isNotEmpty){
        final file=File(path);
        if(!await file.exists())throw StateError('تعذر العثور على صورة طرف العقد، أعد اختيارها');
        if(await file.length()>2500000)throw StateError('اختر صورة أصغر من 2.5 ميغابايت');
        data['${field}Data']=base64Encode(await file.readAsBytes());
      }
    }
    return data;
  }

  Future<CarContractModel> _fromRemote(Map<String,dynamic> body)async{
    if(body.containsKey('sellerPhotoUrlData')||body.containsKey('buyerPhotoUrlData'))return _decodeContract(body);
    return CarContractModel.fromJson(body);
  }

  Future<CarContractModel> _decodeContract(dynamic body) async {
    final data=Map<String,dynamic>.from(body);
    for(final field in ['sellerPhotoUrl','buyerPhotoUrl']){
      data.remove(field);
      final encoded=data.remove('${field}Data');
      if(encoded is String){
        final bytes=base64Decode(encoded);
        final root=await getApplicationSupportDirectory();
        final dir=await Directory('${root.path}/contract-photos').create(recursive:true);
        final file=File('${dir.path}/${sha256.convert(bytes)}.img');
        if(!await file.exists())await file.writeAsBytes(bytes,flush:true);
        data[field]=file.path;
      }
    }
    return CarContractModel.fromJson(data);
  }

  void _guard(String tenant, String id, String sourceTenant) {
    if (tenant.isEmpty || id.isEmpty || id.contains('/') ||
        sourceTenant != tenant || (_box.get(id)?.tenantId ?? tenant) != tenant) {
      throw StateError('تعذّر التحقق من ملكية العقد لهذا المتجر');
    }
  }

  TenantModel _licensed(String id) {
    final shop=LocalDbService.getBox<TenantModel>('tenants').get(id);
    if(shop==null || !shop.hasActiveCarsSubscription) throw StateError('يتطلب اشتراك عقود سيارات فعّال');
    return shop;
  }

  Stream<List<CarContractModel>> watchContracts(String tenantId) async* {
    final shop = _licensed(tenantId);
    if (shop.usesCarsLanMaster) {
      final lan = await LanSession.open(tenantId, 'cars');
      yield* lan.watch('contracts').asyncMap((rows) async =>
        (await Future.wait(rows.map((r) => _decodeContract(r['body']))))
          ..sort((a,b) => b.createdAt.compareTo(a.createdAt)));
      return;
    }
    // 1. Instant local display (0ms load time - Offline first)
    yield getLocalContracts(tenantId);

    // Emit on any local database change
    await for (final _ in _box.watch()) {
      yield getLocalContracts(tenantId);
    }
  }

  Future<void> _syncFromSupabase(String tenantId) async {
    try {
      final contracts = await _supabase.getContracts(tenantId);
      if (contracts.isNotEmpty) {
        for (final contract in contracts) {
          _guard(tenantId, contract.id, contract.tenantId);
          await _box.put(contract.id, contract);
        }
      }
    } catch (e) {
      debugPrint('Supabase background sync note: $e');
    }
  }

  StreamSubscription<QuerySnapshot<Map<String,dynamic>>>? _syncFromFirestore(String tenantId) {
    try {
      return FirebaseFirestore.instance
          .collection('tenants')
          .doc(tenantId)
          .collection('car_contracts')
          .where('tenantId', isEqualTo: tenantId)
          .snapshots()
          .listen((snapshot) async {
        for (final doc in snapshot.docs) {
          try {
            final data = {...doc.data(), 'id': doc.id};
            if (data['tenantId'] != tenantId) continue;
            _guard(tenantId, doc.id, tenantId);
            final contract = await _fromRemote(data);
            _guard(tenantId, contract.id, contract.tenantId);
            await _box.put(contract.id, contract);
          } catch (_) {
            debugPrint('Skipped invalid contract during Firestore sync');
          }
        }
      }, onError: (e) => debugPrint('Firestore fallback sync note: $e'));
    } catch (_) {
      return null;
    }
  }

  /// Save contract locally first, then sync to cloud
  Future<CarContractModel?> saveContract(String tenantId, CarContractModel contract) async {
    final shop = _licensed(tenantId);
    _guard(tenantId, contract.id, contract.tenantId);
    if (shop.usesCarsLanMaster) {
      final lan = await LanSession.open(tenantId, 'cars');
      final result = await lan.submit(id: lan.newId(), writes: [lan.write('contracts',contract.id,await _encodeContract(contract))]);
      return result == null ? null : await _decodeContract(result.single['body']);
    }
    // 1. Local first
    await _box.put(contract.id, contract);

    if (shop.effectiveCarsTier != 'D') return contract;

    // 2. Sync to Supabase SQL Database (New Architecture)
    try {
      await _supabase.upsertContract(contract);
    } catch (e) {
      debugPrint('Supabase save contract error: $e');
    }

    // 3. Sync to Firestore (Fallback)
    try {
      await FirebaseFirestore.instance
          .collection('tenants')
          .doc(tenantId)
          .collection('car_contracts')
          .doc(contract.id)
          .set(contract.toJson());
    } catch (e) {
      debugPrint('Firestore save contract error: $e');
    }
    return contract;
  }

  /// Bulk save contracts (used in Excel import)
  Future<int> batchSaveContracts(String tenantId, List<CarContractModel> contracts) async {
    final shop = _licensed(tenantId);
    if (!shop.isCarsExcelAllowed) throw StateError('الاستيراد غير متاح في هذه الباقة');
    if (contracts.isEmpty) return 0;
    for (final c in contracts) {
      _guard(tenantId, c.id, c.tenantId);
    }

    if (shop.usesCarsLanMaster) {
      final lan = await LanSession.open(tenantId, 'cars');
      final result = await lan.submit(id:lan.newId(), writes:[
        for(final contract in contracts) lan.write('contracts',contract.id,await _encodeContract(contract)),
      ]);
      if(result==null) throw StateError('حُفظ الاستيراد كمسودة بانتظار الرئيسي');
      return result.length;
    }
    // Save locally
    for (final c in contracts) {
      await _box.put(c.id, c);
    }

    if (shop.effectiveCarsTier == 'D') {
      // Sync to Supabase
      try {
        await _supabase.batchUpsertContracts(contracts);
      } catch (e) {
        debugPrint('Supabase batch save error: $e');
      }

      // Sync to Firestore fallback
      try {
        final batch = FirebaseFirestore.instance.batch();
        for (final c in contracts) {
          final docRef = FirebaseFirestore.instance
              .collection('tenants')
              .doc(tenantId)
              .collection('car_contracts')
              .doc(c.id);
          batch.set(docRef, c.toJson());
        }
        await batch.commit();
      } catch (e) {
        debugPrint('Firestore batch save error: $e');
      }
    }

    return contracts.length;
  }

  /// Delete contract
  Future<void> deleteContract(String tenantId, String contractId) async {
    final shop = _licensed(tenantId);
    _guard(tenantId, contractId, tenantId);
    if (shop.usesCarsLanMaster) {
      final lan = await LanSession.open(tenantId, 'cars');
      final result=await lan.submit(id:lan.newId(),writes:[lan.write('contracts',contractId,null)]);
      if(result==null) throw StateError('حُفظ طلب الحذف كمسودة بانتظار الرئيسي');
      return;
    }
    await _box.delete(contractId);

    if (shop.effectiveCarsTier != 'D') return;

    // Supabase
    try {
      await _supabase.deleteContract(tenantId, contractId);
    } catch (e) {
      debugPrint('Supabase delete contract error: $e');
    }

    // Firestore
    try {
      await FirebaseFirestore.instance
          .collection('tenants')
          .doc(tenantId)
          .collection('car_contracts')
          .doc(contractId)
          .delete();
    } catch (e) {
      debugPrint('Firestore delete contract error: $e');
    }
  }

  List<CarContractModel> getLocalContracts(String tenantId) {
    return _box.values.where((c) => c.tenantId == tenantId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }
}
