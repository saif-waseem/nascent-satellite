import 'dart:convert';
import 'dart:io';
import 'master_setup.dart';
import 'gd_lan.dart';

class LocalBooks {
  final String tenant;
  LocalBooks(this.tenant);
  Future<LanSession> get session => LanSession.open(tenant,'pos');
  Future<List<T>> list<T>(String collection,T Function(RecordMap) decode) async =>
    (await session).rows(collection).map((r)=>decode(Map<String,dynamic>.from(r['body']))).toList();
  Stream<List<T>> watch<T>(String collection,T Function(RecordMap) decode) async* {
    yield* (await session).watch(collection).map((rows)=>rows.map((r)=>decode(Map<String,dynamic>.from(r['body']))).toList());
  }
  Future<T?> get<T>(String collection,String id,T Function(RecordMap) decode) async {
    final row=(await session).body(collection,id);return row==null?null:decode(row);
  }
  Future<void> save(String collection,String id,RecordMap data) async{
    final lan=await session;
    final key=id.isEmpty?lan.newId():id;
    await lan.setBody(collection,key,{...data,'id':key,'tenantId':tenant});
  }
  Future<void> remove(String collection,String id)async=> (await session).setBody(collection,id,null);
  Future<void> punch(RecordMap body) async {
    final lan=await session;
    await lan.commitAttendance(body['id'] as String,body);
  }
  Future<void> writePersonnel(String table,String id,RecordMap? data,String actor,String pin) async {
    final lan=await session;
    await lan.commitPersonnel(lan.write(table,id,data),{'id':actor,'pin':pin});
  }
  Future<void> checkPrimary() async {
    if(!masterConfigured(tenant)){
      throw StateError('الاعتماد من الحاسبة الرئيسية فقط');
    }
    final lan=await session;
    final folder='${Platform.environment['LOCALAPPDATA']}/GD ART/LAN/$tenant';
    final config=jsonDecode(await File('$folder/server.json').readAsString());
    if(config['tenant']!=tenant||lan.profile['certificate']!=await File('$folder/cert.pem').readAsString()){
      throw StateError('تحقق من اتصال الحاسبة بالرئيسي');
    }
    await lan.checkPersonnelSupport();
    await lan.refresh();
  }
  Future<void> approveManager(RecordMap data) async {
    final id=data['id'] as String;
    if(!masterConfigured(tenant)||!RegExp(r'^[a-f0-9-]{36}$').hasMatch(id)){
      throw StateError('الاعتماد من الحاسبة الرئيسية فقط');
    }
    final lan=await session;
    final folder='${Platform.environment['LOCALAPPDATA']}/GD ART/LAN/$tenant';
    final receipt=File('$folder/manager-$id.approval');
    await receipt.writeAsString(id,flush:true);
    try{
      await lan.commitPersonnel(lan.write('staff',id,data),{'bootstrap':true});
    }finally{
      if(await receipt.exists())await receipt.delete();
    }
  }
  Future<void> record(String collection,String id,double amount,String type,String? note) async {
    if(!amount.isFinite||amount<=0)throw StateError('المبلغ غير صالح');
    final lan=await session;
    final account=lan.body(collection,id);
    if(account==null)throw StateError('الحساب غير موجود على الجهاز الرئيسي');
    final change=type=='payment'?-amount:amount;
    final tx=lan.newId();
    final result=await lan.submit(id:tx,writes:[
      lan.write(collection,id,{...account,'balance':(account['balance']??0)+change}),
      lan.write('debts',tx,{'id':tx,'tenantId':tenant,'account':id,'collection':collection,'type':type,'amount':amount,'note':note,'date':DateTime.now().toUtc().toIso8601String()}),
    ]);
    if(result==null)throw LanRejected('حُفظت حركة الحساب كمسودة بانتظار الرئيسي');
  }
  Stream<List<RecordMap>> transactions(String collection,String id) =>
    watch('debts',(r)=>r).map((rows)=>rows.where((r)=>r['collection']==collection&&r['account']==id).toList()..sort((a,b)=>b['date'].compareTo(a['date'])));
}
