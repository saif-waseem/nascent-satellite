import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/local_books.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/permissions_provider.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/features/settings/data/staff_repository.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Row = Map<String, dynamic>;

class Master extends LocalBooks {
  Master() : super('shop');
  final rows = <String, Row>{};
  @override
  Future<void> save(String collection, String id, Row data) async {
    rows['$collection/$id'] = data;
  }

  @override
  Future<void> remove(String collection, String id) async {
    rows.remove('$collection/$id');
  }

  @override
  Stream<List<T>> watch<T>(String collection, T Function(Row) decode) async* {
    yield [
      for (final e in rows.entries)
        if (e.key.startsWith('$collection/')) decode(e.value),
    ];
  }
}

class Cloud extends FirestoreRestService {
  Cloud() : super(projectId: 'fake', apiKey: 'fake', authToken: 'fake');
  final writes = <String>[];
  @override
  Future<void> setDocument(
    String path,
    Row data, {
    bool isUpdate = false,
  }) async {
    writes.add(path);
    expect(path.split('/').last, data['id']);
  }

  @override
  Future<List<Row>> runQuery(String collectionId, Row query) async => [
    role.toJson(),
    role.copyWith(tenantId: 'other').toJson(),
  ];
}

TenantModel plan(String tier, [String id = 'shop']) => TenantModel(
  id: id,
  name: id,
  adminIds: [],
  createdAt: DateTime(2025),
  posTier: tier,
  isActive: true,
  isPosEnabled: true,
);
final employee = StaffMemberModel(
  id: '',
  tenantId: 'shop',
  name: 'test',
  roleName: 'reports',
  createdAt: DateTime(2025),
);
const role = PosRoleModel(
  id: '',
  tenantId: 'shop',
  name: 'reports',
  permissions: ['viewReports', 'unknown'],
);
void main() {
  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('staff-test-');
    Hive.init(dir.path);
    Hive.registerAdapter(StaffMemberModelAdapter());
    Hive.registerAdapter(PosRoleModelAdapter());
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
  });
  setUp(() async {
    await (await Hive.openBox<StaffMemberModel>('staff')).clear();
    await (await Hive.openBox<PosRoleModel>('roles')).clear();
  });
  test(
    'A first install, offline save, restart, same IDs across stores and legacy staff',
    () async {
      final repo = StaffRepository(plan('A'));
      expect(await repo.watchStaff('shop').first, isEmpty);
      await repo.saveStaff(employee);
      await repo.saveRole('shop', role);
      await Hive.close();
      final box = await Hive.openBox<StaffMemberModel>('staff');
      await Hive.openBox<PosRoleModel>('roles');
      final saved = (await repo.watchStaff('shop').first).single;
      final savedRole = (await repo.watchRoles('shop').first).single;
      expect(saved.id, isNotEmpty);
      expect(savedRole.id, isNotEmpty);
      final other = StaffRepository(plan('A', 'other'));
      await other.saveStaff(saved.copyWith(tenantId: 'other'));
      await other.saveRole('other', savedRole.copyWith(tenantId: 'other'));
      await repo.deleteRole('shop', savedRole.id);
      await repo.deleteStaff('shop', saved.id);
      expect(await repo.watchStaff('shop').first, isEmpty);
      expect(await repo.watchRoles('shop').first, isEmpty);
      expect((await other.watchStaff('other').first).single.tenantId, 'other');
      expect((await other.watchRoles('other').first).single.tenantId, 'other');
      await box.put('old', employee.copyWith(id: 'old'));
      await repo.saveStaff(employee.copyWith(id: 'old', name: 'changed'));
      expect((await repo.watchStaff('shop').first).single.name, 'changed');
      await expectLater(
        repo.saveRole('shop', role.copyWith(tenantId: 'other')),
        throwsStateError,
      );
      await expectLater(repo.deleteStaff('other', saved.id), throwsStateError);
      await expectLater(
        StaffRepository(null).saveStaff(employee),
        throwsStateError,
      );
    },
  );
  for (final tier in ['B', 'C_MONTHLY']) {
    test(
      '$tier uses master for both tables and ignores foreign rows',
      () async {
        final master = Master();
        StaffRepository client() =>
            StaffRepository(plan(tier), books: (id) => master);
        final a = client(), b = client();
        await a.saveStaff(employee);
        await a.saveRole('shop', role);
        master.rows['roles/other'] = role.copyWith(tenantId: 'other').toJson();
        final saved = (await b.watchStaff('shop').first).single;
        final access = (await b.watchRoles('shop').first).single;
        await b.saveStaff(saved.copyWith(name: 'updated'));
        expect((await a.watchStaff('shop').first).single.name, 'updated');
        await b.deleteStaff('shop', saved.id);
        await b.deleteRole('shop', access.id);
        expect(await a.watchStaff('shop').first, isEmpty);
        expect(await a.watchRoles('shop').first, isEmpty);
        expect(Hive.box<StaffMemberModel>('staff').isEmpty, isTrue);
        expect(Hive.box<PosRoleModel>('roles').isEmpty, isTrue);
      },
    );
  }
  test('D checks store, cloud and session', () async {
    final cloud = Cloud();
    final repo = StaffRepository(plan('D'), cloud: cloud);
    await repo.saveStaff(employee);
    await repo.saveRole('shop', role);
    expect(cloud.writes.map((p) => p.split('/').first), ['staff', 'roles']);
    expect((await repo.watchRoles('shop').first).single, role);
    final offline = StaffRepository(
      plan('D'),
      cloud: FirestoreRestService(projectId: 'test', apiKey: 'test'),
    );
    await expectLater(offline.saveStaff(employee), throwsStateError);
    await expectLater(offline.deleteRole('shop', 'r'), throwsStateError);
  });
  test(
    'removing custom permissions does not grant cashier privileges',
    () async {
      SharedPreferences.setMockInitialValues({'tenant_id': 'shop'});
      final prefs = await SharedPreferences.getInstance();
      final repo = StaffRepository(plan('A'));
      await repo.saveRole('shop', role.copyWith(id: 'r'));
      final scope = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          staffRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(scope.dispose);
      scope.read(currentStaffProvider.notifier).set(employee.copyWith(id: 's'));
      scope.listen(permissionsProvider, (_, next) {});
      await scope.read(roleListProvider('shop').future);
      expect(scope.read(permissionsProvider), {PosPermission.viewReports});
      await Future<void>.delayed(Duration.zero);
      await repo.deleteRole('shop', 'r');
      await Future<void>.delayed(Duration.zero);
      expect(scope.read(permissionsProvider), isEmpty);
    },
  );
}
