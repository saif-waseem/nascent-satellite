package com.saas.ecommerce.user_app

import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity(){
 override fun configureFlutterEngine(engine:io.flutter.embedding.engine.FlutterEngine){
  super.configureFlutterEngine(engine)
  art.gd.orders.OrderChannel.attach(this,engine.dartExecutor.binaryMessenger,false)
 }
}
