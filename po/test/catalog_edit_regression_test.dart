import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/features/products/data/category_repository.dart';
import 'package:pos_app/features/products/data/product_repository.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('local category edits persist and undo restores the saved product', () async {
    final directory = await Directory.systemTemp.createTemp();
    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await Hive.close();
      await directory.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    Hive.init(directory.path);
    Hive.registerAdapter(CategoryModelAdapter());
    Hive.registerAdapter(ProductModelAdapter());
    await Hive.openBox<CategoryModel>('categories');
    await Hive.openBox<ProductModel>('products');
    const tenant = 'local_default';
    final categories = container.read(categoryRepositoryProvider);
    const category = CategoryModel(id: 'c', name: 'قديم', icon: 'folder');
    await categories.save(tenant, category);
    await categories.save(tenant, category.copyWith(name: 'جديد'));
    expect((await categories.getCategories(tenant)).single.name, 'جديد');
    final repo = container.read(productRepositoryProvider);
    const item = ProductModel(id: 'p', tenantId: tenant, name: 'قميص',
        description: '', category: 'c', price: 10, stockQuantity: 1);
    await repo.saveProduct(tenant, item);
    await repo.saveProduct(tenant, item.copyWith(price: 15));
    await repo.undoEntry(tenant, {'id':'p', 'expected':{'price':15.0},
        'restore':{'price':10.0}, 'name':'قميص'});
    expect((await repo.getProducts(tenant)).single.price, 10);
    await categories.deleteCategory(tenant, category.id);
    expect(await categories.getCategories(tenant), isEmpty);
  });
}
