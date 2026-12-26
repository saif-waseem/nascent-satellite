import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'gd_lan.dart';

class PairCode extends StatefulWidget {
  final String tenant,module;
  final Future<void> Function() connected;
  const PairCode({super.key,required this.tenant,required this.module,required this.connected});
  @override State<PairCode> createState()=>_PairCodeState();
}
class _PairCodeState extends State<PairCode>{
  final address=TextEditingController(),name=TextEditingController(),pin=TextEditingController();
  final masters=<String,String>{};
  bool busy=false;
  String message='';
  @override void initState(){super.initState();search();}
  Future<void> search()async{
    RawDatagramSocket? socket;
    try{
      final s=await RawDatagramSocket.bind(InternetAddress.anyIPv4,0);socket=s;s.broadcastEnabled=true;
      s.listen((e){
        if(e!=RawSocketEvent.read)return;
        final d=s.receive();if(d==null||!mounted)return;
        try{final data=jsonDecode(utf8.decode(d.data));if(data['tenant']!=widget.tenant||data['port'] is! int||data['name'] is! String)return;
          final host='${d.address.address}:${data['port']}';
          setState(()=>masters[host]=data['name']);}catch(_){}
      });
      s.send(utf8.encode('GDART/1 ${widget.tenant}'),InternetAddress('255.255.255.255'),18743);
      await Future<void>.delayed(const Duration(seconds:2));
    }catch(_){}finally{socket?.close();}
  }
  Future<void> connect()async{
    if(busy)return;
    setState((){busy=true;message='';});
    HttpClient? client;
    try{
      final parts=address.text.trim().split(':');
      final ip=InternetAddress.tryParse(parts.first);
      final port=parts.length==1?8743:int.tryParse(parts.last);
      if(ip==null||ip.type!=InternetAddressType.IPv4||parts.length>2||port==null||port<1||port>65535||name.text.trim().isEmpty||!RegExp(r'^\d{6}$').hasMatch(pin.text.trim()))throw const FormatException('أدخل عنوان الرئيسي واسم الجهاز والرمز المكوّن من ستة أرقام');
      final socket=await SecureSocket.connect(ip,port,onBadCertificate:(_)=>true,timeout:const Duration(seconds:6));
      final cert=socket.peerCertificate;socket.destroy();
      if(cert==null)throw const FormatException('تعذر التحقق من شهادة الرئيسي');
      final signature=sha256.convert(cert.der).toString().substring(0,16).toUpperCase();
      if(!mounted)return;
      final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('تأكيد هوية الرئيسي'),content:Text('طابق البصمة التالية مع المعروضة على حاسبة الإدارة\n$signature'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('البصمة مطابقة'))]));
      if(ok!=true)return;
      final url='https://${ip.address}:$port';
      final trusted=SecurityContext(withTrustedRoots:false)..setTrustedCertificatesBytes(utf8.encode(cert.pem));
      client=HttpClient(context:trusted)..connectionTimeout=const Duration(seconds:6)..findProxy=((_)=>'DIRECT');
      final request=await client.postUrl(Uri.parse('$url/v1/pair'));request.followRedirects=false;request.headers.contentType=ContentType.json;
      request.write(jsonEncode({'tenant':widget.tenant,'module':widget.module,'pin':pin.text.trim(),'name':name.text.trim()}));
      final response=await request.close().timeout(const Duration(seconds:10));
      final data=jsonDecode(await response.transform(utf8.decoder).join().timeout(const Duration(seconds:10)));
      if(response.statusCode!=200)throw FormatException(data['error']??'تعذر الربط');
      await LanSession.pair(widget.tenant,widget.module,jsonEncode({'tenant':widget.tenant,'module':widget.module,'url':url,'name':name.text.trim(),'token':data['token'],'certificate':cert.pem}));
      await widget.connected();
    }catch(e){if(mounted)setState(()=>message=e is FormatException?e.message:'تعذر الاتصال. تحقق من العنوان والشبكة والرمز.');}
    finally{client?.close(force:true);if(mounted)setState(()=>busy=false);}
  }
  @override void dispose(){address.dispose();name.dispose();pin.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
    TextButton.icon(onPressed:search,icon:const Icon(Icons.search),label:const Text('البحث عن الحاسبة الرئيسية')),
    for(final row in masters.entries) ListTile(title:Text(row.value),subtitle:Text(row.key),onTap:()=>address.text=row.key),
    TextField(controller:address,textDirection:TextDirection.ltr,decoration:const InputDecoration(labelText:'عنوان الحاسبة الرئيسية')),
    TextField(controller:name,maxLength:60,decoration:const InputDecoration(labelText:'اسم هذا الجهاز')),
    TextField(controller:pin,maxLength:6,textDirection:TextDirection.ltr,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'رمز الربط')),
    if(message.isNotEmpty)Text(message),
    FilledButton(onPressed:busy?null:connect,child:const Text('ربط الجهاز')),
  ]);
}
