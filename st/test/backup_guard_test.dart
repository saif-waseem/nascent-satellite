import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_models/shared_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:store_admin/core/services/admin_firestore_service.dart';
import 'package:store_admin/core/services/admin_supabase_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class Backup extends Fake implements AdminFirestoreService {
  final calls = <String>[];
  @override
  Future<void> deleteProduct(String id, String tenant) async {
    calls.add('delete:$tenant/$id');
  }

  @override
  Future<void> updateProduct(ProductModel product, String tenant) async {
    calls.add('update:$tenant/${product.id}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = 'catalog_backup:["sample","p"]';
  const row = {
    'id': 'p',
    'tenant_id': 'sample',
    'name': 'item',
    'stock_quantity': 1,
    'price': 10,
  };
  for (final mode in ['legacy', 'missing', 'delete', 'recreated', 'wrong']) {
    test('admin backup $mode', () async {
      final backup = Backup();
      SharedPreferences.setMockInitialValues({
        key: mode == 'legacy'
            ? '123'
            : mode == 'missing'
            ? 'save:123'
            : 'delete:123',
      });
      final prefs = await SharedPreferences.getInstance();
      final started = Completer<void>();
      final client = SupabaseClient(
        'https://demo.invalid',
        'fixture',
        httpClient: MockClient((req) async {
          started.complete();
          expect(req.url.queryParameters['tenant_id'], 'eq.sample');
          expect(req.url.queryParameters['id'], 'eq.p');
          final body = mode == 'wrong'
              ? [
                  {...row, 'tenant_id': 'other'},
                ]
              : mode == 'recreated'
              ? [row]
              : [];
          return http.Response(
            jsonEncode(body),
            200,
            request: req,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final service = AdminSupabaseService(client, backup);
      addTearDown(() async {
        service.dispose();
        await client.dispose();
      });
      await started.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);
      expect(
        backup.calls,
        mode == 'delete'
            ? ['delete:sample/p']
            : mode == 'recreated'
            ? ['update:sample/p']
            : [],
      );
      expect(prefs.containsKey(key), !['delete', 'recreated'].contains(mode));
    });
  }
  test(
    'delete request that matched nothing cannot enqueue a backup deletion',
    () async {
      SharedPreferences.setMockInitialValues({});
      final client = SupabaseClient(
        'https://demo.invalid',
        'fixture',
        httpClient: MockClient(
          (req) async => http.Response(
            '[]',
            200,
            request: req,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      final service = AdminSupabaseService(client, Backup());
      addTearDown(() async {
        service.dispose();
        await client.dispose();
      });
      await expectLater(service.deleteProduct('p', 'sample'), throwsStateError);
      expect((await SharedPreferences.getInstance()).containsKey(key), isFalse);
    },
  );

  test('category deletion includes a tenant predicate', () async {
    late Uri path;
    final client = SupabaseClient(
      'https://demo.invalid',
      'fixture',
      httpClient: MockClient((req) async {
        path = req.url;
        return http.Response(
          '{"id":"category"}',
          200,
          request: req,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);
    await AdminSupabaseService(client).deleteCategory('category', 'sample');
    expect(path.queryParameters['tenant_id'], 'eq.sample');
    expect(path.queryParameters['id'], 'eq.category');
  });
}
