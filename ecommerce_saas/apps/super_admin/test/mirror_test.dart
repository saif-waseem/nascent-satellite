import 'package:flutter_test/flutter_test.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_admin/core/services/super_admin_firestore_service.dart';

class Remote extends LicenseGateway {
  bool offline = false;
  bool loseConfirmation = false;
  int sends = 0;
  final plans = <String, PlanStatus>{};
  @override
  Future<PlanStatus> status(String id, String key) async => plans[key]!;
  @override
  Future<void> send(String id, String key, PlanStatus plan) async {
    sends++;
    if (offline) throw StateError('504');
    plans[key] = {...plan, 'pending': false};
    if (loseConfirmation) throw StateError('503');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeFirebaseFirestore db;
  late SuperAdminFirestoreService svc;
  late Remote remote;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = FakeFirebaseFirestore();
    remote = Remote();
    svc = SuperAdminFirestoreService(db, remote);
    await db.collection('tenants').doc('test').set({
      'name': 'test',
      'isActive': true,
      'isPosEnabled': true,
      'isCarsEnabled': true,
      'posActivationCode': 'dummy',
      'carsActivationCode': 'fake',
      'posTier': 'B',
      'posDeviceLimit': 2,
      'carsTier': 'A',
      'carsDeviceLimit': 2,
      'posExpiryDate': '2031-01-01T12:30:01.123456Z',
      'carsExpiryDate': '2032-01-02T00:00:00Z',
    });
    final t = await svc.readTenantForLicensing('test');
    for (final m in ['pos', 'cars']) {
      remote.plans[m] = LicenseGateway.plan(t, m);
    }
  });
  test(
    'mirror UTC to microseconds without republishing or changing cars',
    () async {
      final before = await svc.readTenantForLicensing('test');
      remote.plans['pos']!['expiry'] = '2027-12-19T14:19:53.249492+00:00';
      await svc.align(before, 'pos', remote.plans['pos']!);
      final t = await svc.readTenantForLicensing('test');
      expect(
        t.posExpiryDate!.toUtc().toIso8601String(),
        '2027-12-19T14:19:53.249492Z',
      );
      expect(t.carsExpiryDate, before.carsExpiryDate);
      expect(t.posActivationCode, before.posActivationCode);
      expect(remote.sends, 0);
      await expectLater(
        svc.align(before, 'pos', remote.plans['pos']!),
        throwsStateError,
      );
    },
  );
  test('retry after restart does not add days twice', () async {
    final t = await svc.readTenantForLicensing('test');
    remote.offline = true;
    await expectLater(
      svc.changeSubscription(
        t,
        'pos',
        tier: 'B',
        limit: 2,
        delta: 30,
        excel: true,
        branches: false,
        grace: 0,
      ),
      throwsA(isA<SyncPending>()),
    );
    remote.offline = false;
    final fresh = SuperAdminFirestoreService(db, remote);
    await fresh.retryPending();
    await fresh.retryPending();
    expect(remote.sends, 2);
    expect(
      LicenseGateway.expiry(remote.plans['pos']!),
      t.posExpiryDate!.add(const Duration(days: 30)),
    );
    expect((await db.collection('activation_logs').get()).docs.length, 1);
  });
  test(
    '503 after remote commit and restart cannot renew twice or change a different module',
    () async {
      final t = await svc.readTenantForLicensing('test');
      final previousCars = {...remote.plans['cars']!};
      remote.loseConfirmation = true;
      await expectLater(
        svc.changeSubscription(
          t,
          'pos',
          tier: 'B',
          limit: 3,
          delta: 7,
          excel: true,
          branches: false,
          grace: 0,
        ),
        throwsA(isA<SyncPending>()),
      );
      final committed = {...remote.plans['pos']!};
      final fresh = SuperAdminFirestoreService(db, remote);
      remote.loseConfirmation = false;
      await fresh.retryPending();
      await fresh.retryPending();
      expect(remote.plans['pos'], committed);
      expect(remote.sends, 2);
      expect(remote.plans['cars'], previousCars);
      final current = await fresh.readTenantForLicensing('test');
      expect(
        current.posExpiryDate,
        t.posExpiryDate!.add(const Duration(days: 7)),
      );
      expect(current.posActivationCode, t.posActivationCode);
      expect(current.posDeviceLimit, 3);
      expect((await db.collection('activation_logs').get()).docs.length, 1);
    },
  );
  test('disable, restore and reduce cars', () async {
    await svc.setTenantActiveStatus('test', false);
    expect(remote.plans.values.every((v) => v['active'] == false), true);
    await svc.setTenantActiveStatus('test', true);
    final t = await svc.readTenantForLicensing('test');
    await svc.changeSubscription(
      t,
      'cars',
      tier: 'A',
      limit: 3,
      delta: -1,
      excel: false,
      branches: false,
      grace: 0,
    );
    expect(remote.plans['cars']!['capacity'], 3);
    expect(
      LicenseGateway.expiry(remote.plans['cars']!),
      t.carsExpiryDate!.subtract(const Duration(days: 1)),
    );
    expect(remote.plans['pos']!['active'], true);
  });
  test('wait for transfer and mirror final tier', () async {
    final t = await svc.readTenantForLicensing('test');
    await svc.trackTransfer(t, 'pos', 'D');
    remote.plans['pos']!['pending'] = true;
    await svc.retryPending();
    expect((await svc.readTenantForLicensing('test')).effectivePosTier, 'B');
    remote.plans['pos']!.addAll({'pending': false, 'tier': 'D', 'capacity': 4});
    await svc.retryPending();
    final fresh = await svc.readTenantForLicensing('test');
    expect(fresh.effectivePosTier, 'D');
    expect(fresh.posDeviceLimit, 4);
  });
}
