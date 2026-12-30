import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_app/core/models/sync_queue_item.dart';
import 'package:pos_app/core/providers/sync_status_provider.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/features/products/data/product_repository.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_app/core/services/firebase_rest_auth_service.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';
import 'package:pos_app/core/services/cashier_stock_service.dart';

class _Session extends AuthRestNotifier {
  @override
  Future<bool> ensureSession() async => true;
}

class _Transport extends CashierStockService {
  bool offline = true;
  final sent = <String>[];
  @override
  Future<void> writeProduct(String id, Map<String, dynamic> job) async {
    if (offline) throw const SocketException('offline');
    sent.add(job['operation'] as String);
  }
}

class _Backup extends FirestoreRestService {
  _Backup() : super(projectId: 'fake', apiKey: 'test');
  final ack = Completer<void>();
  final calls = <String>[];
  @override
  Future<void> setDocument(
    String path,
    Map<String, dynamic> data, {
    bool isUpdate = false,
  }) async {
    calls.add(path);
    if (calls.length == 2) await ack.future;
  }
}

class OfflineQueue extends SyncStatusNotifier {
  @override
  SyncStatus build() => SyncStatus(
    syncState: SyncState.offline,
    isOnline: true,
    isCloudAllowed: true,
  );
  @override
  Future<void> syncPending() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final shop = TenantModel(
    id: 'sample',
    name: 'local',
    createdAt: DateTime(2026),
    adminIds: [],
    posTier: 'D',
    isPosEnabled: true,
  );
  final original = ProductModel(
    id: 'local',
    tenantId: shop.id,
    name: 'local entry',
    price: 12,
    category: '',
    description: '',
    stockQuantity: 3,
  );
  late Box<ProductModel> products;
  late Box<SyncQueueItem> jobs;
  late ProductRepository repo;
  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('gd-persist-test');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.registerAdapter(TenantModelAdapter());
    Hive.registerAdapter(ProductModelAdapter());
    Hive.registerAdapter(ProductVariantAdapter());
    Hive.registerAdapter(ProductStorageLocationAdapter());
    Hive.registerAdapter(SyncQueueItemAdapter());
    Hive.registerAdapter(SyncActionAdapter());
    await Hive.openBox<TenantModel>('tenants');
    jobs = await Hive.openBox<SyncQueueItem>('sync_queue');
    products = await Hive.openBox<ProductModel>('products');
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({'tenant_id': shop.id});
    final prefs = await SharedPreferences.getInstance();
    await Hive.box<TenantModel>('tenants').put(shop.id, shop);
    await jobs.clear();
    await products.clear();
    await products.put(original.id, original);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        tenantProvider.overrideWith((ref) async => shop),
        syncStatusProvider.overrideWith(OfflineQueue.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(tenantProvider.future);
    repo = container.read(productRepositoryProvider);
  });
  test(
    'D real sync worker restarts offline catalog jobs and waits for each acknowledgement',
    () async {
      final primary = _Transport(), backup = _Backup();
      final prefs = await SharedPreferences.getInstance();
      Future<ProviderContainer> start() async {
        final scope = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            tenantProvider.overrideWith((ref) async => shop),
            authRestServiceProvider.overrideWith(_Session.new),
            cashierStockProvider.overrideWithValue(primary),
            firestoreRestServiceProvider.overrideWithValue(backup),
          ],
        );
        await scope.read(tenantProvider.future);
        scope.read(syncStatusProvider);
        return scope;
      }

      Future<void> waitFor(bool Function() ready) async {
        for (int i = 0; i < 200 && !ready(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      final before = await start();
      final local = before.read(productRepositoryProvider);
      await local.saveProduct(shop.id, original.copyWith(price: 19));
      await local.saveProduct(
        shop.id,
        original.copyWith(id: 'second', name: 'new'),
      );
      await waitFor(
        () => before.read(syncStatusProvider).syncState == SyncState.error,
      );
      expect(jobs.length, 2);
      expect(primary.sent, isEmpty);
      expect(backup.calls, isEmpty);
      before.dispose();
      await products.close();
      await jobs.close();
      jobs = await Hive.openBox<SyncQueueItem>('sync_queue');
      products = await Hive.openBox<ProductModel>('products');
      expect(products.get('local')?.price, 19);
      expect(products.get('second')?.name, 'new');
      expect(jobs.length, 2);
      primary.offline = false;
      final after = await start();
      addTearDown(after.dispose);
      await waitFor(
        () =>
            backup.calls.length == 2 &&
            after.read(syncStatusProvider).pendingWritesCount == 1,
      );
      expect(after.read(syncStatusProvider).completedWritesCount, 1);
      expect(jobs.length, 1);
      backup.ack.complete();
      await waitFor(
        () => after.read(syncStatusProvider).syncState == SyncState.synced,
      );
      expect(primary.sent.toSet().length, 2);
      expect(primary.sent.length, 2);
      expect(jobs, isEmpty);
      expect(products.length, 2);
    },
  );

  Future<List<ProductModel>> refresh(
    List<ProductModel> items, {
    Future<void> Function()? during,
  }) async {
    var reads = 0;
    final list = await http.runWithClient(
      () => repo.getProducts(shop.id),
      () => MockClient((req) async {
        expect(req.method, 'GET');
        reads++;
        await during?.call();
        return http.Response(
          jsonEncode(items.map(ProductCatalog.encode).toList()),
          200,
        );
      }),
    );
    expect(reads, 1);
    return list;
  }

  test(
    'an empty or incomplete cloud read must not erase local items',
    () async {
      final other = original.copyWith(id: 'other');
      await refresh([other]);
      expect(products.get('local')?.name, original.name);
      expect(repo.needsCatalogReview(shop.id, 'local'), isTrue);
      expect(repo.needsCatalogReview(shop.id, 'other'), isFalse);
      await refresh([]);
      expect(products.length, 2);
      await products.close();
      products = await Hive.openBox<ProductModel>('products');
      expect(products.length, 2);
    },
  );
  test(
    'acknowledged during an older cloud request cannot revert a pending edit',
    () async {
      await repo.saveProduct(shop.id, original.copyWith(price: 19));
      expect(jobs.length, 1);
      await refresh(
        [original],
        during: () async {
          await jobs.clear();
        },
      );
      expect(products.get('local')?.price, 19);
    },
  );
  test(
    'offline edit persists across restart and blocks a stale result',
    () async {
      await repo.saveProduct(shop.id, original.copyWith(price: 22));
      await jobs.close();
      jobs = await Hive.openBox<SyncQueueItem>('sync_queue');
      expect(jobs.length, 1);
      await refresh([original]);
      expect(products.get(original.id)?.price, 22);
    },
  );
  test('a local create remains recoverable and queued after restart', () async {
    await repo.saveProduct(
      shop.id,
      original.copyWith(id: '', name: 'new item'),
    );
    final id = jobs.values.single.id;
    expect(id, isNotEmpty);
    expect(repo.pendingProducts(shop.id), contains(id));
    expect(repo.pendingProducts('different'), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getKeys().singleWhere(
      (k) => k.startsWith('catalog_undo/cashier/sample/'),
    );
    expect(jsonDecode(prefs.getString(key)!)['expected']['name'], 'new item');
    await products.close();
    products = await Hive.openBox<ProductModel>('products');
    await refresh([original]);
    expect(products.get(id)?.name, 'new item');
    expect(repo.needsCatalogReview(shop.id, id), isFalse);
  });
  test('explicit archived flag remains authoritative', () async {
    final list = await refresh([original.copyWith(isArchived: true)]);
    expect(list, isEmpty);
    expect(products.get(original.id)?.isArchived, isTrue);
  });
  test('unexpected response from a different store is ignored', () async {
    await refresh([original.copyWith(tenantId: 'other', name: 'wrong')]);
    expect(products.get(original.id)?.name, original.name);
  });
  test(
    'cross-store id collision cannot overwrite a product or enqueue a write',
    () async {
      await products.put(original.id, original.copyWith(tenantId: 'other'));
      await expectLater(repo.saveProduct(shop.id, original), throwsStateError);
      expect(jobs.isEmpty, isTrue);
      expect(products.get(original.id)?.tenantId, 'other');
    },
  );
}
