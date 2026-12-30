import 'dart:async';
import 'dart:io';
import 'package:cars_app/core/models/sync_queue_item.dart';
import 'package:cars_app/features/cars/data/car_contracts_repository.dart';
import 'package:cars_app/features/cars/data/contract_upload.dart';
import 'package:cars_app/features/cars/data/contract_mirror.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';

Future<void> until(bool Function() done) async {
  for (int i = 0; i < 150 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  test(
    'D offline save, Excel, delete, crash recovery and confirmed retries are isolated by tenant',
    () async {
      final dir = await Directory.systemTemp.createTemp('car-journal-');
      Hive.init(dir.path);
      Hive.registerAdapter(TenantModelAdapter());
      Hive.registerAdapter(CarContractModelAdapter());
      Hive.registerAdapter(SyncActionAdapter());
      Hive.registerAdapter(SyncQueueItemAdapter());
      Future<void> open() async {
        await Hive.openBox<TenantModel>('tenants');
        await Hive.openBox<CarContractModel>('car_contracts');
        await Hive.openBox<SyncQueueItem>('sync_queue');
        await Hive.openBox<int>('cars_revisions');
      }

      await open();
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      final tenant = TenantModel(
        id: 'shop',
        name: 's',
        adminIds: [],
        createdAt: DateTime(2026),
        isActive: true,
        isCarsEnabled: true,
        carsTier: 'D',
        carsExcelEnabled: true,
      );
      await Hive.box<TenantModel>('tenants').put('shop', tenant);
      final c = CarContractModel(
        id: 'a',
        tenantId: 'shop',
        sellerName: 's',
        buyerName: 'b',
        carModelName: 'car',
        priceTotal: 10,
        pricePaid: 10,
        priceRemaining: 0,
        createdAt: DateTime(2026),
      );
      final failed = <String>[];
      final queue = ContractUpload('shop', (shop, id, data, op) async {
        failed.add(op);
        throw const SocketException('offline');
      }, () => true);
      final scope = ProviderContainer(
        overrides: [contractUploadProvider('shop').overrideWith((_) => queue)],
      );
      scope.listen(contractUploadProvider('shop'), (_, _) {});
      final repo = scope.read(carContractsRepositoryProvider);
      await repo.saveContract('shop', c);
      await repo.batchSaveContracts('shop', [
        c.copyWith(id: 'b'),
        c.copyWith(id: 'c'),
      ]);
      await repo.deleteContract('shop', 'c');
      await until(() => queue.progress.value.waiting);
      expect(queue.progress.value.pending, 4);
      expect(queue.progress.value.completed, 0);
      expect(
        repo.getLocalContracts('shop').map((e) => e.id),
        unorderedEquals(['a', 'b']),
      );
      expect(ContractUpload('other', queue.push, () => true).jobs, isEmpty);
      // Simulate a crash after journal persistence, before the rows are written.
      await Hive.box<CarContractModel>('car_contracts').clear();
      scope.dispose();
      queue.dispose();
      await Hive.close();
      await open();
      final calls = <String>[], ops = <String>[];
      final gate = Completer<void>();
      bool allowed = false;
      final restored = ContractUpload('shop', (shop, id, data, op) async {
        calls.add(data == null ? 'delete $id' : 'save $id');
        ops.add(op);
        if (calls.length == 2) await gate.future;
      }, () => allowed);
      addTearDown(restored.dispose);
      await restored.drain();
      expect(calls, isEmpty);
      allowed = true;
      await restored.recover();
      final rows = Hive.box<CarContractModel>('car_contracts');
      expect(rows.keys, unorderedEquals(['a', 'b']));
      final sending = restored.drain();
      await until(() => calls.length == 2);
      expect(restored.progress.value.completed, 1);
      expect(restored.progress.value.pending, 3);
      expect(ops.first, failed.first);
      gate.complete();
      await sending;
      expect(calls, ['save a', 'save b', 'save c', 'delete c']);
      expect(ops.toSet().length, 4);
      expect(restored.jobs, isEmpty);
      expect(restored.progress.value.pending, 0);
      final snapshot = Completer<Map<String, dynamic>>();
      final mirror = ContractMirror(
        restored,
        (data) async => CarContractModel.fromJson(data),
        request: (_, _) => snapshot.future,
      );
      final inFlight = mirror.refresh();
      await restored.save([
        SyncQueueItem(
          id: 'a',
          collectionPath: 'car_contracts/a',
          createdAt: DateTime.now(),
          action: SyncAction.update,
          data: {...c.toJson(), 'buyerName': 'edited', '_operation': 'edit'},
        ),
      ]);
      await until(() => restored.jobs.isEmpty);
      snapshot.complete({
        'topic': 'test',
        'rows': [
          {'revision': 1, 'id': 'a', 'body': c.toJson()},
        ],
      });
      await inFlight;
      mirror.dispose();
      expect(rows.get('a')!.buyerName, 'edited');
      final fresh = ContractMirror(
        restored,
        (data) async => CarContractModel.fromJson(data),
        request: (_, _) async => {
          'topic': 'test',
          'rows': [
            {'revision': 2, 'id': 'b', 'body': null},
          ],
        },
      );
      await fresh.refresh();
      fresh.dispose();
      expect(rows.containsKey('b'), isFalse);
      expect(Hive.box<int>('cars_revisions').get(revisionKey('shop', null)), 2);
    },
  );
}
