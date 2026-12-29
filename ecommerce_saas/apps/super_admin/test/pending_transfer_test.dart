import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_admin/features/shared/providers.dart';
import 'package:super_admin/features/tenants/presentation/widgets/subscription_dialog.dart';
import 'package:super_admin/core/services/super_admin_firestore_service.dart';

class Plans extends LicenseGateway {
  final actions = <PlanStatus>[];
  @override
  Future<void> checkPersonnel(String shop) async => throw StateError('offline');
  bool loseReply = false;
  final PlanStatus state = {
    'tier': 'B',
    'capacity': 10,
    'active': true,
    'expiry': '2032-01-01T00:00:00Z',
    'pending': true,
    'id': 'job1',
    'target': 'D',
    'remaining': 1,
    'progress': {'saved': 3, 'matched': 2, 'total': 9},
    'devices': [
      {'label': 'DCBA1234', 'ready': false},
    ],
    'requestedCapacity': 10,
  };
  @override
  Future<PlanStatus> status(String id, String module) async => {...state};
  @override
  Future<PlanStatus> manage(String id, String module, PlanStatus input) async {
    actions.add(input);
    if(input['op']=='assign'){
      state['devices']=[{'label':input['label'],'mover':true}];
      return {'assigned':true};
    }
    if (input['op'] == 'waive') {
      state['automatic']=true;
      state['waived'] = true;
      return {...state};
    }
    if (input['op'] == 'begin') {
      state.addAll({
        'pending': true,
        'target': input['target'],
        'requestedCapacity': input['capacity'],
      });
      return {...state, 'remaining': 3};
    }
    if (input['op'] != 'cancel' || input['id'] != state['id'])
      throw StateError('unexpected');
    state['pending'] = false;
    if (loseReply) throw StateError('lost reply');
    return {'pending': false};
  }
}

void main() {
  test(
    'unavailable staff blocks only POS transfers involving D before begin',
    () async {
      final api = Plans();
      await expectLater(
        api.beginTransfer('shop', 'pos', 'B', 'D', 2),
        throwsStateError,
      );
      await expectLater(
        api.beginTransfer('shop', 'pos', 'D', 'A', 2),
        throwsStateError,
      );
      expect(api.actions, isEmpty);
      await api.beginTransfer('shop', 'pos', 'A', 'B', 2);
      await api.beginTransfer('shop', 'cars', 'B', 'D', 2);
      expect(api.actions.length, 2);
    },
  );
  test('never cancel a replaced or claimed request', () async {
    final api = Plans();
    final old = {...api.state};
    api.state['id'] = 'replacement';
    await expectLater(api.cancelTransfer('shop', 'pos', old), throwsStateError);
    api.state.addAll({'id': 'job1', 'claimed': true});
    await expectLater(api.cancelTransfer('shop', 'pos', old), throwsStateError);
    expect(api.actions, isEmpty);
  });
  test('lost acknowledgement only causes a read', () async {
    final api = Plans()..loseReply = true;
    final result = await api.cancelTransfer('shop', 'pos', {...api.state});
    expect(result['pending'], isFalse);
    expect(api.actions, [
      {'op': 'cancel', 'id': 'job1'},
    ]);
  });

  testWidgets(
    'existing B to D request is visible on a phone; cancel needs confirmation and unlocks settings',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(340, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = FakeFirebaseFirestore(), api = Plans();
      final service = SuperAdminFirestoreService(db, api);
      final doc = db.collection('tenants').doc('shop');
      await doc.set({
        'name': 'shop',
        'isActive': true,
        'isPosEnabled': true,
        'posTier': 'B',
        'posDeviceLimit': 10,
        'posActivationCode': 'demo',
        'posExpiryDate': api.state['expiry'],
      });
      final before = await service.readTenantForLicensing('shop');
      await service.trackTransfer(before, 'pos', 'D');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            superAdminFirestoreServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubscriptionDialog(tenant: before, lang: 'ar'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final f = find.text(label);
        await tester.ensureVisible(f);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(f);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        if (find.byType(AlertDialog).evaluate().isEmpty)
          await tester.pumpAndSettle();
      }

      expect(find.text('نقل قيد الانتظار من B إلى D'), findsOneWidget);
      expect(find.textContaining('المتبقي 4 من 9'), findsOneWidget);
      expect(find.textContaining('DCBA1234'), findsOneWidget);
      expect(find.text('حفظ الباقة والأجهزة'), findsNothing);
      expect(find.textContaining('نشر بيانات Firebase'), findsNothing);
      await tap('تحديث حالة النقل');
      await tap('المتابعة دون انتظار باقي الأجهزة');
      await tap('رجوع');
      expect(api.actions, isEmpty);
      await tap('المتابعة دون انتظار باقي الأجهزة');
      await tap('تأكيد تجاوز الانتظار');
      expect(api.actions.single, {
        'op': 'waive',
        'id': 'job1',
        'confirmed': true,
        'automatic': true,
      });
      expect(find.textContaining('لم يُحدّد جهاز النقل الصحيح'),findsOneWidget);
      await tap('رمز الجهاز DCBA1234');
      await tap('اعتماد جهاز النقل');
      expect(api.actions.last['op'],'assign');
      expect(find.text('جهاز النقل'),findsOneWidget);
      expect(find.text('المتابعة دون انتظار باقي الأجهزة'), findsNothing);
      api.actions.clear();
      await tap('إلغاء طلب النقل');
      await tap('رجوع');
      expect(api.actions, isEmpty);
      await tap('إلغاء طلب النقل');
      await tap('تأكيد إلغاء الطلب');
      expect(api.actions.single, {'op': 'cancel', 'id': 'job1'});
      expect(find.text('حفظ الباقة والأجهزة'), findsOneWidget);
      expect(find.text('إلغاء طلب النقل'), findsNothing);
      expect((await doc.get()).data()!['posTier'], 'B');
      expect((await doc.get()).data()!['posDeviceLimit'], 10);
      expect((await db.collection('activation_logs').get()).size, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
