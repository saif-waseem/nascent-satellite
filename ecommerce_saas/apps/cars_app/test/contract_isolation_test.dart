import 'dart:io';
import 'package:cars_app/core/services/cars_supabase_service.dart';
import 'package:cars_app/features/cars/data/car_contracts_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test(
    'a local contract ID cannot be overwritten or deleted from another shop',
    () async {
      final dir = await Directory.systemTemp.createTemp('cars-tenant-');
      final scope = ProviderContainer(
        overrides: [
          carsSupabaseServiceProvider.overrideWith(
            (_) => throw StateError('unexpected cloud access'),
          ),
        ],
      );
      addTearDown(() async {
        scope.dispose();
        await Hive.close();
        await dir.delete(recursive: true);
      });
      Hive.init(dir.path);
      Hive.registerAdapter(TenantModelAdapter());
      Hive.registerAdapter(CarContractModelAdapter());
      final shops = await Hive.openBox<TenantModel>('tenants');
      final contracts = await Hive.openBox<CarContractModel>('car_contracts');
      for (final id in ['a', 'b']) {
        await shops.put(
          id,
          TenantModel(
            id: id,
            name: id,
            adminIds: [],
            createdAt: DateTime(2026),
            isActive: true,
            isCarsEnabled: true,
            carsTier: 'A',
          ),
        );
      }
      final repo = scope.read(carContractsRepositoryProvider);
      final c = CarContractModel(
        id: 'same',
        tenantId: 'a',
        sellerName: 's',
        buyerName: 'b',
        carModelName: 'car',
        priceTotal: 10,
        pricePaid: 10,
        priceRemaining: 0,
        createdAt: DateTime(2026),
      );
      await repo.saveContract('a', c);
      await expectLater(repo.saveContract('b', c), throwsStateError);
      await expectLater(
        repo.saveContract('b', c.copyWith(tenantId: 'b')),
        throwsStateError,
      );
      await expectLater(repo.deleteContract('b', c.id), throwsStateError);
      expect(contracts.get(c.id)?.tenantId, 'a');
      expect(repo.getLocalContracts('b'), isEmpty);
      await repo.deleteContract('a', c.id);
      expect(contracts.isEmpty, isTrue);
    },
  );
  test('cloud deletion includes the tenant and contract filters', () async {
    final calls = <http.Request>[];
    final client = SupabaseClient(
      'https://local.invalid',
      'fake',
      httpClient: MockClient((req) async {
        calls.add(req);
        return http.Response('', 204, request: req);
      }),
    );
    addTearDown(client.dispose);
    final service = CarsSupabaseService(client);
    expect(await service.deleteContract('a', 'same'), isTrue);
    final call = calls.single;
    expect(call.method, 'DELETE');
    expect(call.url.path, '/rest/v1/car_contracts');
    expect(call.url.queryParameters, containsPair('tenant_id', 'eq.a'));
    expect(call.url.queryParameters, containsPair('id', 'eq.same'));
  });
}
