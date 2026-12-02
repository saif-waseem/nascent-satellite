import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/category_model.dart';
import '../models/product_catalog.dart';

class CategoryCatalog {
  static Uri _uri(String tenant, [String? id]) =>
      Uri.parse('${ProductCatalog.url}/rest/v1/categories').replace(queryParameters: {
        'tenant_id': 'eq.$tenant',
        if (id != null) 'id': 'eq.$id',
        'select': 'id,name,icon',
        'order': 'id.asc',
      });
  static final _headers = {'apikey': ProductCatalog.key, 'Content-Type': 'application/json'};

  static Future<List<CategoryModel>> read(String tenant) async {
    final uri = _uri(tenant);
    final categories = <CategoryModel>[];
    while (true) {
      final page = uri.replace(queryParameters: {...uri.queryParameters, 'limit':'250',
        if (categories.isNotEmpty) 'id':'gt.${categories.last.id}'});
      final res = await http.get(page, headers: _headers).timeout(const Duration(seconds: 10));
      _check(res);
      final rows = jsonDecode(res.body) as List;
      categories.addAll(rows.map((row) => CategoryModel.fromJson(row as Map<String,dynamic>)));
      if (rows.length < 250) return categories;
    }
  }

  static Future<void> save(String tenant, CategoryModel category) async {
    final uri = Uri.parse('${ProductCatalog.url}/rest/v1/categories');
    final response = await http.post(uri, headers: {..._headers,'Prefer':'resolution=merge-duplicates'},
        body: jsonEncode({...category.toJson(), 'tenant_id':tenant})).timeout(const Duration(seconds: 10));
    _check(response);
  }

  static Future<void> remove(String tenant, String id) async {
    _check(await http.delete(_uri(tenant,id), headers:_headers).timeout(const Duration(seconds:10)));
  }

  static void _check(http.Response response) {
    if(response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('تعذّر الاتصال بتصنيفات Supabase (${response.statusCode})');
    }
  }

  static List<CategoryModel> merge(List<CategoryModel> primary, List<CategoryModel> legacy) =>
      {for(final item in [...legacy,...primary]) item.id:item}.values.toList()..sort((a,b)=>a.name.compareTo(b.name));
}
