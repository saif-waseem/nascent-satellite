import 'master_setup.dart';
import 'dart:async';
import 'dart:io';
import 'pair_code.dart';
import 'package:flutter/material.dart';
import 'gd_lan.dart';

class LanGate extends StatefulWidget {
  final String tenant,module;
  final Widget child;
  final bool monthly;
  const LanGate({super.key,this.monthly=false,required this.tenant,required this.module,required this.child});
  @override State<LanGate> createState()=>_LanGateState();
}
class _LanGateState extends State<LanGate> {
  final controller=TextEditingController();
  LanSession? session;
  String? message;
  bool busy=false, syncing=false, online=false;
  Timer? timer;
  @override void initState(){super.initState();load();}
  Future<void> load() async {
    try{
      await LanSession.preparePrimary(widget.tenant,widget.module);
      final value=await LanSession.open(widget.tenant,widget.module);
      if(!mounted)return;
      setState(()=>session=value);
      await tick();
      if(mounted)timer=Timer.periodic(const Duration(seconds:2),(_)=>tick());
    }catch(e){if(mounted)setState(()=>message=e.toString());}
  }
  Future<void> tick() async {
    if(syncing || session==null)return;
    syncing=true;
    try {
      await session!.refresh();
      for(final d in session!.drafts){
        if(session!.rejection(d['id'])!=null)continue;
        try{if(await session!.submit(id:d['id'])==null)break;}on LanRejected catch(e){message=e.message;}
      }
      online=true;
    }catch(e){
      online=false;
      if(e is StateError || e is HttpException){
        try{session=await LanSession.open(widget.tenant,widget.module);}catch(_){}
      }
    }finally{syncing=false;if(mounted)setState((){});}
  }
  String _date(dynamic value){
    final date=DateTime.tryParse(value?.toString()??'')?.toLocal();
    if(date==null)return 'لم تُرفع نسخة بعد';
    return MaterialLocalizations.of(context).formatMediumDate(date)+' '+TimeOfDay.fromDateTime(date).format(context);
  }
  bool fileMode=false;
  bool get localMaster{
    if(!Platform.isWindows || !RegExp(r'^[A-Za-z0-9_-]+(?: [A-Za-z0-9_-]+)*$').hasMatch(widget.tenant))return false;
    final file=File('${Platform.environment['LOCALAPPDATA']}/GD ART/LAN/${widget.tenant}/server.json');
    return file.existsSync();
  }
  Future<void> manage()async{
    if(busy)return;
    setState(()=>busy=true);
    try{message=await openMasterSetup(widget.tenant,widget.module);}
    catch(e){message=e.toString();}
    finally{if(mounted)setState(()=>busy=false);}
  }
  @override void dispose(){timer?.cancel();controller.dispose();super.dispose();}
  @override Widget build(BuildContext context){
    if(session==null)return Scaffold(appBar:AppBar(title:const Text('ربط الجهاز بالشبكة المحلية')),body:ListView(padding:const EdgeInsets.all(20),children:[
      Text('المتجر ${widget.tenant}'),
      if(Platform.isWindows)OutlinedButton.icon(onPressed:manage,icon:const Icon(Icons.desktop_windows),label:const Text('إعداد أو إدارة هذه الحاسبة كرئيسية')),
      if(localMaster)FilledButton(onPressed:busy?null:load,child:const Text('إعادة الاتصال بالرئيسي')),
      SwitchListTile(value:fileMode,onChanged:(v)=>setState(()=>fileMode=v),title:const Text('استخدام ملف الربط')),
      if(!fileMode)PairCode(tenant:widget.tenant,module:widget.module,connected:load),
      if(fileMode)TextField(controller:controller,minLines:2,maxLines:4,decoration:const InputDecoration(labelText:'الصق محتوى ملف ربط الجهاز')),
      if(message!=null) Text(message!),
      if(fileMode)FilledButton(onPressed:busy?null:()async{setState(()=>busy=true);try{await LanSession.pair(widget.tenant,widget.module,controller.text);controller.clear();message=null;await load();}catch(e){message=e.toString();}finally{if(mounted)setState(()=>busy=false);}},child:const Text('ربط بالجهاز الرئيسي')),
    ]));
    final drafts=session!.drafts;
    return Column(children:[
      if(localMaster)TextButton.icon(onPressed:manage,icon:const Icon(Icons.desktop_windows),label:const Text('الجهاز الرئيسي · إدارة الأجهزة')),
      Material(child:SafeArea(bottom:false,child:ListTile(dense:true,leading:Icon(online?Icons.lan:Icons.wifi_off),
        title:Text(online?(localMaster?'متصل بخدمة الرئيسي':('جهاز فرعي · '+(session!.profile['name']?.toString()??'متصل بالجهاز الرئيسي'))):'الرئيسي غير متصل • تُحفظ العمليات كمسودات'),
        onTap:drafts.isEmpty?null:()=>showDialog(context:context,builder:(ctx)=>AlertDialog(
          title:const Text('المسودات المحلية'),
          content:SizedBox(width:420,child:ListView(shrinkWrap:true,children:[
            for(final d in drafts) ListTile(
              title:Text(d['sale']!=null?'فاتورة ${d['sale']['id']}':'تعديل ${(d['writes'] as List).first['id']}'),
              subtitle:Text(session!.rejection(d['id'])??'بانتظار تأكيد الجهاز الرئيسي'),
              trailing:session!.rejection(d['id'])==null?null:TextButton(
                child:const Text('إلغاء المسودة المرفوضة'),
                onPressed:()async{
                  final approved=await showDialog<bool>(context:ctx,builder:(confirm)=>AlertDialog(
                    title:const Text('إلغاء هذه المسودة؟'),actions:[
                      TextButton(onPressed:()=>Navigator.pop(confirm),child:const Text('عودة')),
                      FilledButton(onPressed:()=>Navigator.pop(confirm,true),child:const Text('إلغاء المسودة')),
                    ]));
                  if(approved!=true)return;
                  await session!.discardRejected(d['id']);
                  if(ctx.mounted)Navigator.pop(ctx);
                  if(mounted)setState((){});
                },
              ),
            )
          ])),
        )),
        subtitle:drafts.isEmpty?null:Text(message??'مسودات تنتظر الاعتماد: ${drafts.length}'),
      ))),
      if(widget.monthly && session!.backup==null)
        Material(child:ListTile(dense:true,title:Text(online?'النسخ الشهري بانتظار إعداد الرئيسي':'اتصل بالرئيسي لمعرفة حالة النسخ الشهري'))),
      if((widget.monthly?session!.backup:null) case final backup?)
        Material(child:ListTile(dense:true,
          title:Text('آخر نسخة مؤكدة: '+_date(backup['last'])),
          subtitle:Text(((DateTime.tryParse(backup['due']?.toString()??'')?.isBefore(DateTime.now())??false)?'موعد مستحق بانتظار الرفع: ':'موعد الرفع القادم: ')+_date(backup['due'])))),
      Expanded(child:widget.child),
    ]);
  }
}
