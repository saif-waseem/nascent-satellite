import 'package:gd_health/order_alerts.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';
import 'package:user_app/core/services/firestore_service.dart';

class SilentSync extends OrderStockSync {
  SilentSync() : super(() async => null);
  @override
  void enqueue(String order) {}
}

void main() {
  test(
    'retry after commit returns the real receipt without another stock, coupon or points movement',
    () async {
      final db = FakeFirebaseFirestore();
      final service = FirestoreService(firestore: db, stockSync: SilentSync());
      const product = ProductModel(
        id: 'p',
        tenantId: 'shop',
        name: 'كتاب',
        price: 100,
        description: '',
        category: 'كتب',
        stockQuantity: 10,
      );
      final p = db.collection('products').doc('p');
      final u = db.collection('users').doc('u');
      final coupon = db.collection('coupons').doc('c');
      await p.set(product.toJson());
      await u.set({'loyaltyPoints': 10, 'pendingPoints': 0});
      await coupon.set({'usageCount': 0});
      OrderModel make(double total, int qty) => OrderModel(
        id: 'stable-id',
        tenantId: 'shop',
        userId: 'u',
        userName: 'U',
        userPhone: '1',
        address: 'a',
        date: DateTime(2026),
        total: total,
        items: [
          {'id': 'p', 'quantity': qty},
        ],
        couponCode: 'C',
        pointsAwarded: 4,
        pointsRedeemed: 2,
      );
      final first = await service.placeOrder(
        make(200, 2),
        attempt: 'stable-id',
        editing: false,
        couponId: 'c',
      );
      expect(first.applied, isTrue);
      final doc = db.collection('orders').doc('stable-id');
      final field = OrderAlerts.field('shop');
      final firstEvent = (await doc.get()).data()![field];
      expect(firstEvent, isNotNull);
      final created = (await doc.get()).data()!['gdOrderCreatedAt'];
      expect(created, isNotNull);
      expect((await doc.get()).data()!['gdOrderStatusAt'], isNull);
      expect(
        (await doc.get()).data()!.containsKey(OrderAlerts.field('another')),
        false,
      );
      await db.collection('orders').doc('stable-id').update({
        'tracking': 'Shipped',
      });
      final retry = await service.placeOrder(
        make(300, 3),
        attempt: 'stable-id',
        editing: false,
        couponId: 'c',
      );
      expect(retry.applied, isFalse);
      expect(retry.order.total, 200);
      expect(retry.order.tracking, 'Shipped');
      expect((await p.get()).data()!['stockQuantity'], 8);
      expect((await u.get()).data()!['pendingPoints'], 4);
      expect((await u.get()).data()!['loyaltyPoints'], 8);
      expect((await coupon.get()).data()!['usageCount'], 1);
      final edit = await service.placeOrder(
        make(300, 3),
        attempt: 'revision',
        editing: true,
        couponId: 'c',
      );
      expect(edit.applied, isTrue);
      expect((await doc.get()).data()!['gdOrderCreatedAt'], created);
      await db.collection('orders').doc('stable-id').update({
        'status': 'completed',
      });
      final again = await service.placeOrder(
        make(300, 3),
        attempt: 'revision',
        editing: true,
        couponId: 'c',
      );
      expect(again.order.status, OrderStatus.completed);
      expect(again.applied, isFalse);
      expect((await doc.get()).data()![field], firstEvent);
      expect((await p.get()).data()!['stockQuantity'], 7);
      expect((await db.collection('orders').get()).docs.length, 1);
    },
  );
}
