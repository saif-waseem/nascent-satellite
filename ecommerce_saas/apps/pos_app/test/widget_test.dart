import 'dart:io';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_legacy_shell/main.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:shared_models/shared_models.dart';

void main(){
 test('legacy import keeps existing data, scopes shops and never replays a sale',()async{
   final tmp=await Directory.systemTemp.createTemp('pos-import-');
   Hive.init(tmp.path);
   addTearDown(()async{await Hive.close();await tmp.delete(recursive:true);});
   Hive.registerAdapter(ProductModelAdapter());
   Hive.registerAdapter(SalesInvoiceModelAdapter());
   Hive.registerAdapter(SalesInvoiceStatusAdapter());
   final products=await Hive.openBox<ProductModel>('products');
   final sales=await Hive.openBox<SalesInvoiceModel>('sales');
   await Hive.openBox<CategoryModel>('categories');
   await Hive.openBox<PurchaseInvoiceModel>('purchases');
   await Hive.openBox<CustomerModel>('customers');
   await Hive.openBox<SupplierModel>('suppliers');
   await Hive.openBox<ExpenseModel>('expenses');
   await Hive.openBox<StaffMemberModel>('staff');
   final db=FakeFirebaseFirestore();
   await db.doc('products/book').set({'name':'book','tenantId':'one','stockQuantity':8,'price':100});
   await db.doc('products/other').set({'tenantId':'two'});
   await db.doc('sales_invoices/inv').set({'date':DateTime.utc(2025),'tenantId':'one','totalAmount':100,'receiptNumber':'12','items':[]});
   await copyCache(db,'one');
   await db.doc('products/book').update({'stockQuantity':3});
   await copyCache(db,'one');
   expect(products.length,1);
   expect(products.get('book')!.stockQuantity,8);
   expect(sales.length,1);
   expect(sales.get('inv')!.receiptNumber,'12');
 });
}