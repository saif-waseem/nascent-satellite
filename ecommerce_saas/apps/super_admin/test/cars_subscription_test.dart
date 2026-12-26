import 'package:shared_models/shared_models.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_admin/core/services/super_admin_firestore_service.dart';

void main() {
  test(
    'cars renewal uses the authorized root log and retries once per code',
    () async {
      final db = FakeFirebaseFirestore();
      final doc = db.collection('tenants').doc('fixture');
      await doc.set({
        'name': 'Fixture',
        'posActivationCode': 'POS-OLD',
        'carsExpiryDate': '2099-01-01T00:00:00Z',
      });
      final service = SuperAdminFirestoreService(db);
      for (var i = 0; i < 2; i++) {
        await service.activateCarsModule(doc.id, ' car-test ', 10, tier: 'D');
      }
      final data = (await doc.get()).data()!;
      expect(data['isCarsEnabled'], true);
      expect(data['carsTier'], 'D');
      expect(data['carsActivationCode'], 'CAR-TEST');
      expect(data['posActivationCode'], 'POS-OLD');
      expect(DateTime.parse(data['carsExpiryDate']), DateTime.utc(2099, 1, 11));
      final log = (await db.collection('activation_logs').get()).docs.single
          .data();
      expect(log['type'], 'CARS');
      expect(log['tenantId'], doc.id);
      expect(log.containsKey('activationCode'), false);
      expect((await doc.collection('activation_logs').get()).docs, isEmpty);
      final old=TenantModel.fromJson({...data,'id':doc.id});
      Future<void> reduce()=>service.changeSubscription(old,'cars',tier:'D',limit:1,delta:-4,excel:false,branches:false,grace:0);
      await reduce();
      expect(DateTime.parse((await doc.get()).data()!['carsExpiryDate']),DateTime.utc(2099,1,7));
      await expectLater(reduce(),throwsStateError);
      expect((await db.collection('activation_logs').get()).docs.length,2);
      await doc.update({'carsExpiryDate':null});
      await service.activateCarsModule(doc.id,'CAR-TEST',30);
      expect((await doc.get()).data()!['carsExpiryDate'],isNotNull);
    },
  );
}
