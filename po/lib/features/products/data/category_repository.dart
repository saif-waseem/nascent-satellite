import 'package:gd_lan/gd_lan.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../core/providers/tenant_provider.dart';
import '../../../core/services/firestore_rest_service.dart';
import '../../../core/services/local_db_service.dart';

class CategoryRepository {
  final Ref ref;
  CategoryRepository(this.ref);

  Future<bool> _local(String tenant) async {
    if (tenant == 'local_default') return true;
    final shop = await ref.read(tenantProvider.future);
    if (shop == null || shop.id != tenant) throw StateError('تعذر تحديد اشتراك المتجر');
    return !shop.isPosCloudAllowed;
  }

  Future<void> save(String tenant, CategoryModel category) async {
    if(ref.read(tenantProvider).value?.usesPosLanMaster == true) await (await LanSession.open(tenant,'pos')).setBody('categories',category.id,{...category.toJson(),'tenantId':tenant});
    if (await _local(tenant)) {
      await LocalDbService.getBox<CategoryModel>('categories').put('$tenant/${category.id}', category);
      return;
    }
    await CategoryCatalog.save(tenant,category);
    await ref.read(firestoreRestServiceProvider).setDocument('categories/${category.id}',
        {...category.toJson(), 'tenantId':tenant}, isUpdate:true);
  }

  Future<void> deleteCategory(String tenant, String id) async {
    if(ref.read(tenantProvider).value?.usesPosLanMaster == true) await (await LanSession.open(tenant,'pos')).setBody('categories',id,null);
    if (await _local(tenant)) {
      await LocalDbService.getBox<CategoryModel>('categories').delete('$tenant/$id');
      return;
    }
    await CategoryCatalog.remove(tenant,id);
    await ref.read(firestoreRestServiceProvider).deleteDocument('categories/$id');
  }

  Future<List<CategoryModel>> getCategories(String tenant) async {
    if (tenant.isEmpty) return [];
    if (await _local(tenant)) {
      final box=LocalDbService.getBox<CategoryModel>('categories');
      return [for(final key in box.keys.whereType<String>()) if(key.startsWith('$tenant/')) box.get(key)!]
          ..sort((a,b)=>a.name.compareTo(b.name));
    }
    final legacy = ref.read(firestoreRestServiceProvider).runQuery('categories', {
      'where': {'fieldFilter':{'field':{'fieldPath':'tenantId'}, 'op':'EQUAL','value':{'stringValue':tenant}}}
    }).then((rows)=>rows.map(CategoryModel.fromJson).toList());
    List<CategoryModel> primary;
    try { primary = await CategoryCatalog.read(tenant); } catch (_) { return legacy; }
    return CategoryCatalog.merge(primary, await legacy);
  }
}
final categoryRepositoryProvider = Provider((ref) => CategoryRepository(ref));
