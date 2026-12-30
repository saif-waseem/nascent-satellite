import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/local_books.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/permissions_provider.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:flutter/material.dart';
import 'package:pos_app/features/common/presentation/widgets/staff_roles_tab.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/features/settings/data/staff_repository.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Row = Map<String, dynamic>;

class Master extends LocalBooks {
  Master() : super('shop');
  final rows = <String, Row>{};
  @override
  Future<void> writePersonnel(
    String table,
    String id,
    Row? body,
    String who,
    String pin,
  ) async {
    expect(who, 'm');
    if (body == null) {
      await remove(table, id);
    } else {
      await save(table, id, body);
    }
  }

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

StaffMemberModel actor() =>
    employee.copyWith(id: 'm', roleName: 'admin', pinCode: '1234');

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
      final repo = StaffRepository(plan('A'), authorizedActor: actor);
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
      final other = StaffRepository(
        plan('A', 'other'),
        authorizedActor: () => actor().copyWith(tenantId: 'other'),
      );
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
        StaffRepository client() => StaffRepository(
          plan(tier),
          authorizedActor: actor,
          books: (id) => master,
        );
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
  test(
    'first manager requires owner approval and no local personnel are uploaded',
    () async {
      const code = '1234567890ABCDEF1234';
      final calls = <Row>[];
      final repo = StaffRepository(
        plan('A'),
        call: (shop, request) async {
          calls.add(request);
          if (request['code'] != code) throw StateError('denied');
          return {'id': '11111111-1111-1111-1111-111111111111'};
        },
      );
      await expectLater(repo.saveStaff(employee), throwsStateError);
      await expectLater(repo.saveRole('shop', role), throwsStateError);
      await expectLater(
        repo.setupManager('shop', '00000000000000000000', 'manager', '4567'),
        throwsStateError,
      );
      expect(await repo.watchStaff('shop').first, isEmpty);
      await repo.setupManager('shop', code, 'manager', '4567');
      final manager = (await repo.watchStaff('shop').first).single;
      expect(manager.roleName, 'admin');
      expect(manager.pinCode, '4567');
      expect(calls.last, {'op': 'bootstrap', 'tier': 'A', 'code': code});
      await expectLater(
        repo.setupManager('shop', code, 'again', '4321'),
        throwsStateError,
      );
      expect(calls.length, 2);
      expect(canManageStaff(manager.copyWith(isActive: false), []), isFalse);
      expect(canManageStaff(manager.copyWith(pinCode: ''), []), isFalse);
      expect(
        canManageStaff(manager.copyWith(roleName: 'cashier'), []),
        isFalse,
      );
    },
  );
  testWidgets(
    'staff panel blocks a guest and a cashier while allowing the authorized manager',
    (tester) async {
      SharedPreferences.setMockInitialValues({'tenant_id': 'shop'});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          tenantProvider.overrideWith((ref) async => plan('A')),
        ],
      );
      addTearDown(container.dispose);
      await container.read(tenantProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: StaffRolesTab())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('اعتماد مدير المتجر'), findsOneWidget);
      expect(find.text('إضافة موظف'), findsNothing);
      final manager = actor();
      final clerk = employee.copyWith(
        id: 'c',
        roleName: 'cashier',
        pinCode: '1234',
      );
      await tester.runAsync(() async {
        await Hive.box<StaffMemberModel>(
          'staff',
        ).putAll({'shop/m': manager, 'shop/c': clerk});
      });
      await tester.pumpAndSettle();
      expect(find.text('اعتماد مدير المتجر'), findsNothing);
      expect(find.text('إضافة موظف'), findsNothing);
      final session = container.read(currentStaffProvider.notifier);
      session.set(clerk);
      await tester.pumpAndSettle();
      expect(find.text('تعريف الأدوار'), findsNothing);
      final repo = container.read(staffRepositoryProvider);
      await expectLater(repo.saveStaff(employee), throwsStateError);
      session.set(manager);
      await tester.pumpAndSettle();
      expect(find.text('إضافة موظف'), findsOneWidget);
      expect(find.text('تعريف الأدوار'), findsOneWidget);
      await expectLater(repo.deleteStaff('shop', manager.id), throwsStateError);
      session.set(null);
      await expectLater(repo.deleteStaff('shop', clerk.id), throwsStateError);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  test('D reopens protected staff and permissions only for the same shop and device during outage', () async {
    FlutterSecureStorage.setMockInitialValues({'seat_key_pos':'fixture'});
    final online = StaffRepository(plan('D'), call: (_, request) async => {
      'rows': request['table'] == 'staff'
        ? [employee.toJson(), employee.copyWith(tenantId: 'other').toJson()]
        : [role.toJson()]
    });
    expect((await online.watchStaff('shop').first).single, employee);
    expect((await online.watchRoles('shop').first).single, role);
    final offline = StaffRepository(plan('D'), online: false);
    expect((await offline.watchStaff('shop').first).single, employee);
    expect((await offline.watchRoles('shop').first).single, role);
    await expectLater(offline.watchStaff('other').first, throwsStateError);
    final denied = StaffRepository(plan('D'), call: (_, request) async => throw StateError('403'));
    await expectLater(denied.watchStaff('shop').first, throwsStateError);
    await expectLater(offline.watchStaff('shop').first, throwsA(isA<SocketException>()));
    await const FlutterSecureStorage().write(key: 'seat_key_pos', value: 'replaced');
    await expectLater(offline.watchRoles('shop').first, throwsA(isA<SocketException>()));
  });
  test(
    'D sends a scoped management request and requires confirmation',
    () async {
      final writes = <Row>[];
      final repo = StaffRepository(
        plan('D'),
        authorizedActor: actor,
        call: (shop, request) async {
          if (request['op'] == 'list')
            return {
              'rows': [
                role.toJson(),
                role.copyWith(tenantId: 'other').toJson(),
              ],
            };
          writes.add(request);
          return {'saved': true};
        },
      );
      await repo.saveStaff(employee);
      await repo.saveRole('shop', role);
      expect(writes.map((r) => r['table']), ['staff', 'roles']);
      expect(writes.first['actor'], 'm');
      expect((await repo.watchRoles('shop').first).single, role);
      final offline = StaffRepository(
        plan('D'),
        authorizedActor: actor,
        call: (s, r) async => {},
      );
      await expectLater(offline.saveStaff(employee), throwsStateError);
      await expectLater(offline.deleteRole('shop', 'r'), throwsStateError);
    },
  );
  test(
    'removing custom permissions does not grant cashier privileges',
    () async {
      SharedPreferences.setMockInitialValues({'tenant_id': 'shop'});
      final prefs = await SharedPreferences.getInstance();
      final repo = StaffRepository(plan('A'), authorizedActor: actor);
      await repo.saveRole('shop', role.copyWith(id: 'r'));
      final scope = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          staffReaderProvider.overrideWithValue(repo),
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
