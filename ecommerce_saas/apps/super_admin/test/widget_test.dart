import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:super_admin/features/tenants/presentation/widgets/subscription_dialog.dart';

void main() {
  testWidgets(
    'separate POS and car recovery controls in subscription settings',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tenant = TenantModel(
        id: 'test',
        name: 'تجربة',
        adminIds: [],
        createdAt: DateTime(2026),
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Directionality(
                textDirection: TextDirection.rtl,
                child: SubscriptionDialog(tenant: tenant, lang: 'ar'),
              ),
            ),
          ),
        ),
      );
      expect(find.text('تنزيل نسخة نقل الكاشير'), findsOneWidget);
      final publish = find.text(
        'نشر بيانات Firebase لهذا الاشتراك إلى Supabase',
      );
      expect(publish, findsOneWidget);
      await tester.tap(find.text('عقود السيارات'));
      await tester.pumpAndSettle();
      expect(find.textContaining('دائم'), findsNothing);
      expect(find.text('تنزيل نسخة نقل العقود'), findsOneWidget);
      expect(publish, findsOneWidget);
      await tester.tap(find.text('المتجر'));
      await tester.pumpAndSettle();
      expect(publish, findsNothing);
    },
  );
}
