import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gd_lan/gd_lan.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import '../services/local_db_service.dart';
import '../../features/products/data/product_repository.dart';
import '../../features/sales/presentation/providers/sales_pos_provider.dart';

class CashierLanCache extends ConsumerStatefulWidget {
  final String tenant;
  final Widget child;
  const CashierLanCache({super.key,required this.tenant,required this.child});
  @override ConsumerState<CashierLanCache> createState()=>_CashierLanCacheState();
}
class _CashierLanCacheState extends ConsumerState<CashierLanCache> {
  final subscriptions=<StreamSubscription>[];
  String? error;
  @override void initState(){super.initState();start();}
  Future<void> start() async {
    try{
      final lan=await LanSession.open(widget.tenant,'pos');
      if(!mounted)return;
      void bind<T>(String remote,String local,T Function(Map<String,dynamic>) decode,{bool scoped=false}){
        final box=LocalDbService.getBox<T>(local);
        subscriptions.add(lan.watchChanges(remote).asyncMap((rows) async {
          for(final row in rows){
            if(!mounted)return;
            final id=scoped?'${widget.tenant}/${row['id']}':row['id'];
            if(row['body']==null){await box.delete(id);}else{await box.put(id,decode(Map<String,dynamic>.from(row['body'])));}
          }
          if(mounted && remote=='products')ref.read(productStockVersionProvider.notifier).increment();
          if(mounted && remote=='sales')ref.invalidate(salesListProvider);
        }).listen((_) {},onError:(Object e){if(mounted)setState(()=>error=e.toString());}));
      }
      bind<ProductModel>('products','products',ProductModel.fromJson);
      bind<CustomerModel>('customers','customers',CustomerModel.fromJson);
      bind<CategoryModel>('categories','categories',CategoryModel.fromJson,scoped:true);
      bind<SalesInvoiceModel>('sales','sales',SalesInvoiceModel.fromJson);
    }catch(e){if(mounted)setState(()=>error=e.toString());}
  }
  @override void dispose(){for(final sub in subscriptions){sub.cancel();}super.dispose();}
  @override Widget build(BuildContext context)=>error==null?widget.child:Scaffold(body:Center(child:Text(error!)));
}
