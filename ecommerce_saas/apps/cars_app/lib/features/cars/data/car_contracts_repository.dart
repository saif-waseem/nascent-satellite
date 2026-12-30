import 'contract_mirror.dart';
import 'package:gd_lan/device_seat.dart';
import 'contract_upload.dart';
import 'package:uuid/uuid.dart';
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
    final session = ref.watch(contractUploadProvider(tenantId));
    if (session == null) return const Stream.empty();
    final subscription=repo._syncFromFirestore(tenantId,session);
    ref.onDispose(()=>subscription?.cancel());
  }
  return repo.watchContracts(tenantId);
});

final contractUploadProvider = Provider.autoDispose.family<ContractUpload?,String>((ref,shop){
  final tier=ref.watch(tenantProvider.select((v)=>v.value?.effectiveCarsTier));
  final current=ref.watch(tenantIdProvider);
  if (tier != 'D' || current != shop) return null;
  final repo=ref.watch(carContractsRepositoryProvider);
  final queue=ContractUpload(shop,repo.push,( ){
    final tenant=LocalDbService.getBox<TenantModel>('tenants').get(shop);
    return ref.mounted && ref.read(tenantIdProvider)==shop &&
      tenant?.effectiveCarsTier=='D' && tenant?.hasActiveCarsSubscription==true;
  });
  ref.onDispose(queue.dispose);
  return queue;
});

final contractStartupProvider = FutureProvider.autoDispose.family<void,String>((ref,shop) async {
  final session = ref.watch(contractUploadProvider(shop));
  if(session == null) return;
  await session.recover();
  if(ref.mounted){
    final mirror=ContractMirror(session,ref.read(carContractsRepositoryProvider)._fromRemote);
    ref.onDispose(mirror.dispose);
    mirror.start();
    unawaited(session.drain());
  }
});

class CarTransfer extends TransferData{
  final CarContractsRepository repo;
  final String tenant,tier;
  CarTransfer(this.repo,this.tenant,this.tier);
  CollectionReference<Map<String,dynamic>> get remote=>FirebaseFirestore.instance.collection('tenants').doc(tenant).collection('car_contracts');
  @override Future<void> checkPending()async{
    if(LocalDbService.getBox<SyncQueueItem>('sync_queue').values.any((job)=>job.data['tenantId']==tenant))throw StateError('توجد عمليات معلّقة');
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
  ContractUpload queue(String shop) => _ref.read(contractUploadProvider(shop)) ??
      (throw StateError('المتجر غير نشط'));
  SyncQueueItem _job(String shop,String id,CarContractModel? contract) => SyncQueueItem(
    id:id,collectionPath:'car_contracts/$id',createdAt:DateTime.now(),
    action:contract==null?SyncAction.delete:SyncAction.update,
    data:{...?contract?.toJson(),'id':id,'tenantId':shop,'_operation':const Uuid().v4()},
  );

  // Persist selected images outside the picker cache before committing the row.
  Future<CarContractModel> _local(CarContractModel contract) async {
    if(contract.sellerPhotoUrl==null && contract.buyerPhotoUrl==null)return contract;
    return _decodeContract(await _encodeContract(contract));
  }

  Future<void> push(String shop,String id,CarContractModel? contract,String operation) async {
    _guard(shop,id,contract?.tenantId??shop);
    if (_licensed(shop).effectiveCarsTier!='D') throw StateError('توقفت المزامنة');
    final body=contract==null?null:await _encodeContract(contract);
    final result=await DeviceSeat.carsSync(shop,{
      'op':contract==null?'delete':'put','id':id,'operation':operation,
      'body':?body,
    });
    if(result['ack']!=operation) throw StateError('تعذّر تأكيد رفع العقد');
    await LocalDbService.getBox<int>('cars_revisions').put(revisionKey(shop,id),0);
    unawaited(_backup(shop,id,body));
  }

  // Firestore is only a compatibility copy. Never let a stale snapshot
  // replace a local edit, a Supabase record or a confirmed deletion.
  Future<void> _backup(String shop,String id,Map<String,dynamic>? body) async {
    try{
      if(_licensed(shop).effectiveCarsTier!='D')return;
      final doc=FirebaseFirestore.instance.collection('tenants').doc(shop).collection('car_contracts').doc(id);
      if(body==null){
        await doc.delete();
      }else if(utf8.encode(jsonEncode(body)).length<=950000){
        await doc.set(body);
      }
    }catch(_){debugPrint('Secondary contract backup unavailable');}
  }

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
    return _decodeContract(body);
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

  StreamSubscription<QuerySnapshot<Map<String,dynamic>>>? _syncFromFirestore(String tenantId,ContractUpload session) {
    try {
      return FirebaseFirestore.instance
          .collection('tenants')
          .doc(tenantId)
          .collection('car_contracts')
          .where('tenantId', isEqualTo: tenantId)
          .snapshots()
          .listen((snapshot) async {
        if(snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) return;
        for (final doc in snapshot.docs) {
          if (!session.active || session.pending(doc.id)) continue;
          try {
            final data = {...doc.data(), 'id': doc.id};
            if (data['tenantId'] != tenantId) continue;
            _guard(tenantId, doc.id, tenantId);
            final revisions=LocalDbService.getBox<int>('cars_revisions');
            final key=revisionKey(tenantId,doc.id);
            if(revisions.containsKey(key) || _box.containsKey(doc.id))continue;
            final generation=session.generation;
            final contract=await _fromRemote(data);
            await session.whileIdle(generation,()async{
              _guard(tenantId,contract.id,contract.tenantId);
              if(!revisions.containsKey(key) && !_box.containsKey(doc.id)){
                await _box.put(doc.id,contract);
              }
            });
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
    final saved=await _local(contract);
    if(shop.effectiveCarsTier=='D'){
      await queue(tenantId).save([_job(tenantId,saved.id,saved)]);
    } else {
      await _box.put(saved.id,saved);
      await _box.flush();
    }
    return saved;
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
    final local = <CarContractModel>[];
    for (final contract in contracts) {
      local.add(await _local(contract));
    }
    if (shop.effectiveCarsTier == 'D') {
      await queue(tenantId).save([for(final c in local) _job(tenantId,c.id,c)]);
    } else {
      await _box.putAll({for (final c in local) c.id:c});
      await _box.flush();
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
    if (shop.effectiveCarsTier == 'D') {
      await queue(tenantId).save([_job(tenantId,contractId,null)]);
    } else {
      await _box.delete(contractId);
      await _box.flush();
    }
  }

  List<CarContractModel> getLocalContracts(String tenantId) {
    return _box.values.where((c) => c.tenantId == tenantId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }
}
