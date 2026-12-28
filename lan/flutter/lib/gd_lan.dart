import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'master_setup.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

typedef RecordMap = Map<String,dynamic>;
class LanRejected implements Exception {
  final String message;
  final int? status;
  LanRejected(this.message,[this.status]);
  @override String toString()=>message;
}
class LanSession {
  final String tenant, module;
  final Box<String> _box;
  final RecordMap profile;
  final HttpClient _http;
  static const vault = FlutterSecureStorage();
  static final _sessions=<String,Future<LanSession>>{};
  Future<void>? _refreshing;
  LanSession._(this.tenant,this.module,this.profile,this._box,this._http);

  static String _key(String tenant,String module)=>'lan_${module}_${base64Url.encode(utf8.encode(tenant)).replaceAll('=','')}';
  // Only this Windows account's existing primary can start its local server.
  static final _starting=<String,Future<void>>{};
  static Future<void> preparePrimary(String tenant,String module) {
    final key=_key(tenant,module);
    return _starting.putIfAbsent(key,()=>_startPrimary(tenant,module).whenComplete((){_starting.remove(key);}));
  }
  static Future<void> _startPrimary(String tenant,String module) async {
    if(!masterConfigured(tenant)||!['pos','cars'].contains(module))return;
    final root='${Platform.environment['LOCALAPPDATA']}/GD ART/LAN/$tenant';
    final config=File('$root/server.json');
    final cfg=jsonDecode(await config.readAsString());
    if(cfg['tenant']!=tenant)throw LanRejected('راجع إعدادات الرئيسي لهذا المتجر');
    final address=InternetAddress(cfg['address']);
    final port=cfg['port'] as int;
    final interfaces=await NetworkInterface.list(type:InternetAddressType.IPv4);
    if(!interfaces.any((i)=>i.addresses.contains(address))) throw LanRejected('تغيّر عنوان الشبكة. راجع إعدادات الرئيسي');
    final key=_key(tenant,module);
    final stored=await vault.read(key:key);
    final url='https://${address.address}:$port';
    if(stored!=null && jsonDecode(stored)['url']!=url)return;
    Future<bool> listening() async {
      try {
        final socket=await Socket.connect(address,port,timeout:const Duration(milliseconds:500));
        socket.destroy();
        return true;
      } on SocketException {return false;}
    }
    if(!await listening()){
      final folder=File(Platform.resolvedExecutable).parent.path+'/master';
      await Process.start('$folder/node.exe',['$folder/server.mjs',config.path],mode:ProcessStartMode.detached);
      for(int i=0;i<20;i++){
        await Future<void>.delayed(const Duration(milliseconds:250));
        if(await listening())break;
        if(i==19)throw LanRejected('تعذر تشغيل خدمة الرئيسي. افتح إدارة الأجهزة');
      }
    }
    if(stored!=null)return;
    final matches=(cfg['devices'] as List).where((e)=>e['module']==module).toList();
    if(matches.length!=1)return;
    final hash=matches.single['digest'] as String;
    if(!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash))return;
    final file=File('$root/pair-$module-${hash.substring(0,10)}.json');
    if(!await file.exists())return;
    final raw=await file.readAsString();
    final p=jsonDecode(raw);
    if(p['url']!=url || p['certificate']!=await File('$root/cert.pem').readAsString() ||
       sha256.convert(utf8.encode(p['token'])).toString()!=hash)return;
    await pair(tenant,module,raw);
  }
  static Future<LanSession> open(String tenant,String module) {
    final key=_key(tenant,module);
    return _sessions.putIfAbsent(key,() async {
      try {
        final stored=await vault.read(key:key);
        if(stored==null) throw LanRejected('اربط هذا الجهاز بالرئيسي أولاً');
        final profile=Map<String,dynamic>.from(jsonDecode(stored));
        final path=(await getApplicationSupportDirectory()).path;
        final box=await Hive.openBox<String>(key.toLowerCase(),path:'$path/gd-lan/$key');
        return LanSession._(tenant,module,profile,box,_client(profile));
      } catch(e) { _sessions.remove(key); rethrow; }
    });
  }
  static HttpClient _client(RecordMap profile) {
    final ctx=SecurityContext(withTrustedRoots:false);
    ctx.setTrustedCertificatesBytes(utf8.encode(profile['certificate'] as String));
    return HttpClient(context:ctx)..connectionTimeout=const Duration(seconds:4)..findProxy=((_)=>'DIRECT');
  }
  static Future<void> pair(String tenant,String module,String encoded) async {
    final p=Map<String,dynamic>.from(jsonDecode(encoded));
    if(p['tenant']!=tenant || p['module']!=module || Uri.parse(p['url']).scheme!='https') throw LanRejected('ملف الربط لا يخص هذا الاشتراك');
    final client=_client(p);
    try {
      final info=await _request(client,p,'GET','/v1/info',null);
      if(info['tenant']!=tenant||info['module']!=module)throw LanRejected('الجهاز الرئيسي تابع لاشتراك مختلف');
      final key=_key(tenant,module);
      final old=await vault.read(key:key);
      if(old!=null && jsonDecode(old)['certificate']!=p['certificate']) throw LanRejected('هذا الجهاز مرتبط بقاعدة رئيسية أخرى');
      await vault.write(key:key,value:encoded);
      final oldSession=_sessions.remove(key);
      if(oldSession!=null) (await oldSession)._http.close();
    } finally {client.close(force:true);}
  }
  static Future<RecordMap> _request(HttpClient http,RecordMap p,String method,String route,RecordMap? body) async {
    final request=await http.openUrl(method,Uri.parse(p['url']).resolve(route)).timeout(const Duration(seconds:5));
    request.followRedirects=false;
    request.headers.set(HttpHeaders.authorizationHeader,'Bearer ${p['token']}');
    if(body!=null){request.headers.contentType=ContentType.json;request.write(jsonEncode(body));}
    final response=await request.close().timeout(const Duration(seconds:10));
    final data=jsonDecode(await utf8.decoder.bind(response).join().timeout(const Duration(seconds:15))) as RecordMap;
    if(response.statusCode!=200) throw LanRejected(data['error']?.toString()??'رفض الرئيسي الطلب',response.statusCode);
    return data;
  }
  String _rowKey(String collection,String id)=>'row/$collection/$id';
  List<RecordMap> rows(String collection)=>_box.keys.whereType<String>().where((k)=>k.startsWith('row/$collection/')).map((k)=>jsonDecode(_box.get(k)!) as RecordMap).where((r)=>r['body']!=null).toList();
  List<RecordMap> get drafts=>_box.keys.whereType<String>().where((k)=>k.startsWith('draft/')).map((k)=>jsonDecode(_box.get(k)!) as RecordMap).toList();
  Future<void> _apply(List rows) async {
    final updates=<String,String>{};
    for(final entry in rows){
      final k=_rowKey(entry['collection'],entry['id']);
      final prior=_box.get(k);
      if(prior==null || jsonDecode(prior)['revision']<entry['revision']) updates[k]=jsonEncode(entry);
    }
    await _box.putAll(updates);
  }
  RecordMap? get backup {
    final saved=_box.get('backup');
    return saved==null?null:jsonDecode(saved) as RecordMap;
  }
  Future<void> refresh() => _refreshing ??= _pull().whenComplete(() { _refreshing=null; });
  Future<void> _pull() async {
      while(true){
        final cursor=int.parse(_box.get('cursor')??'0');
        final result=await _request(_http,profile,'GET','/v1/changes?after=$cursor',null);
        final currentBackup=result['backup'];
        if(currentBackup==null){
          if(_box.containsKey('backup'))await _box.delete('backup');
        }else{
          final encoded=jsonEncode(currentBackup);
          if(encoded!=_box.get('backup'))await _box.put('backup',encoded);
        }
        final generation=result['generation'] as String?;
        if(generation!=null && generation!=_box.get('generation')){
          for(final key in _box.keys.whereType<String>().where((k)=>k.startsWith('row/')).toList()){
            final old=jsonDecode(_box.get(key)!);
            old['revision']=-1;
            old['body']=null;
            await _box.put(key,jsonEncode(old));
          }
          await _box.put('cursor','0');
          await _box.put('generation',generation);
          continue;
        }
        await _apply(result['rows']);
        if(result['cursor']!=null)await _box.put('cursor',result['cursor'].toString());
        if(result['more']!=true)break;
      }

  }
  RecordMap write(String collection,String id,RecordMap? body) {
    final row=_box.get(_rowKey(collection,id));
    return {'collection':collection,'id':id,'base':row==null || jsonDecode(row)['revision']==-1?0:jsonDecode(row)['revision'],'body':body};
  }
  Future<void> checkPersonnelSupport() async {
    final info=await _request(_http,profile,'GET','/v1/info',null);
    if(info['tenant']!=tenant||info['module']!='pos'||info['personnel']!=1){
      throw StateError('حدّث خدمة الكاشير على الرئيسي وأعد تشغيلها قبل استخدام الرمز');
    }
  }
  // A clock event is only confirmed by the primary. Never queue a stale punch.
  Future<void> commitAttendance(String id,RecordMap body) async {
    final result=await _request(_http,profile,'POST','/v1/commit',{
      'id':newId(),'tenant':tenant,'generation':_box.get('generation'),
      'writes':[write('attendance',id,body)],
    });
    await _apply(result['rows']);
  }

  // Personnel changes require a live manager. Never persist their PIN in a retry draft.
  Future<void> commitPersonnel(RecordMap change,RecordMap proof) async {
    final result=await _request(_http,profile,'POST','/v1/personnel',{
      'id':newId(),'tenant':tenant,'generation':_box.get('generation'),
      'writes':[change],'personnel':proof,
    });
    await _apply(result['rows']);
  }
  Future<List?> submit({required String id,List<RecordMap>? writes,RecordMap? sale}) async {
    final key='draft/$id';
    final encoded=_box.get(key)??jsonEncode({'id':id,'tenant':tenant,'generation':_box.get('generation'),if(writes!=null)'writes':writes,if(sale!=null)'sale':sale});
    await _box.put(key,encoded);
    try{
      final result=await _request(_http,profile,'POST','/v1/commit',jsonDecode(encoded));
      await _apply(result['rows']);
      await _box.delete(key);
      await _box.delete('review/');
      return result['rows'];
    }on LanRejected catch(error){
      if(error.status==409)await _box.put('review/$id',error.message);
      rethrow;
    }on SocketException{return null;}on TimeoutException{return null;}on HttpException{return null;}
  }
  Stream<List<RecordMap>> watchChanges(String collection) async* {
    // Subscribe before reading the snapshot so a commit during the first yield cannot be missed.
    final events=StreamIterator(_box.watch());
    var next=events.moveNext();
    try {
      yield [for(final k in _box.keys.whereType<String>().where((k)=>k.startsWith('row/$collection/'))) jsonDecode(_box.get(k)!) as RecordMap];
      while(await next){
        final event=events.current;
        next=events.moveNext();
        if(event.key.toString().startsWith('row/$collection/'))yield [jsonDecode(event.value as String) as RecordMap];
      }
    }finally{await events.cancel();}
  }
  Stream<List<RecordMap>> watch(String collection) {
    // Listen before taking the snapshot. A paused listener must not miss the
    // first change or wait for another Hive event to cancel its subscription.
    late final StreamController<List<RecordMap>> controller;
    StreamSubscription? subscription;
    var dirty=false;
    void emit() {
      if (controller.isPaused) {
        dirty=true;
        return;
      }
      dirty=false;
      try {
        controller.add(rows(collection));
      } catch (error, stack) {
        controller.addError(error,stack);
      }
    }
    controller=StreamController<List<RecordMap>>(
      onListen: () {
        subscription=_box.watch().listen((event) {
          if (event.key.toString().startsWith('row/$collection/')) emit();
        },onError:controller.addError,onDone:controller.close);
        emit();
      },
      onResume: () { if(dirty) emit(); },
      onCancel: () async { await subscription?.cancel(); },
    );
    return controller.stream;
  }
  String? rejection(String id)=>_box.get('review/$id');
  Future<void> discardRejected(String id) async {
    if(rejection(id)==null) throw LanRejected('لم يؤكد الرئيسي رفض هذه المسودة');
    await _box.delete('draft/$id');
    await _box.delete('review/$id');
  }
  RecordMap? body(String collection,String id) {
    final row=_box.get(_rowKey(collection,id));
    return row==null?null:jsonDecode(row)['body'] as RecordMap?;
  }
  Future<void> setBody(String collection,String id,RecordMap? body) async {
    final result=await submit(id:newId(),writes:[write(collection,id,body)]);
    if(result==null)throw LanRejected('حُفظ التعديل كمسودة بانتظار الرئيسي');
  }
  String newId()=>const Uuid().v4();
}
