package com.saas.ecommerce.store_admin

import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity(){
 override fun configureFlutterEngine(engine:io.flutter.embedding.engine.FlutterEngine){
  super.configureFlutterEngine(engine)
  art.gd.orders.OrderChannel.attach(this,engine.dartExecutor.binaryMessenger,true)
 }
}
