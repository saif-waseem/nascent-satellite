import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/features/products/data/product_repository.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('legacy unlicensed session requires activation', () async {
    SharedPreferences.setMockInitialValues({'tenant_id':'local_default'});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides:[sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    expect(container.read(tenantIdProvider), isEmpty);
    expect(await container.read(tenantProvider.future), isNull);
  });

  test('paid A saves to its own shop without opening a cloud queue', () async {
    final directory = await Directory.systemTemp.createTemp();
    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await Hive.close();
      await directory.delete(recursive:true);
    });
    SharedPreferences.setMockInitialValues({});
    Hive.init(directory.path);
    Hive.registerAdapter(TenantModelAdapter());
    Hive.registerAdapter(ProductModelAdapter());
    final tenants = await Hive.openBox<TenantModel>('tenants');
    await Hive.openBox<ProductModel>('products');
    const id = 'paid-shop';
    await tenants.put(id,TenantModel(id:id,name:'shop',adminIds:[],createdAt:DateTime(2026),
        isActive:true,isPosEnabled:true,posTier:'A'));
    final repo = container.read(productRepositoryProvider);
    await repo.saveProduct(id,const ProductModel(id:'p',tenantId:id,name:'item',
        description:'',category:'c',price:3,stockQuantity:1));
    expect((await repo.getProducts(id)).single.tenantId,id);
    expect(Hive.isBoxOpen('sync_queue'),isFalse);
  });
}
