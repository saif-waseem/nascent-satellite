import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/features/common/presentation/widgets/devices_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'Windows remembers label fields after rebuilding the settings screen',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'windows_label_driver_paper': false,
        'label_protocol': 'tspl',
      });

      await tester.binding.setSurfaceSize(const Size(960, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<void> open() async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: Scaffold(body: DevicesTab())),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('طابعة ويندوز الافتراضية'), findsNWidgets(2));
        expect(find.textContaining('بالمليمتر'), findsNothing);
        expect(find.textContaining('TSPL'), findsNothing);
        expect(find.textContaining('التعرف التلقائي'), findsNothing);
      }

      await open();
      for (final title in ['اسم المنتج', 'السعر', 'الرقم أسفل الباركود']) {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox());
      await open();
      final flags = tester
          .widgetList<SwitchListTile>(find.byType(SwitchListTile))
          .map((w) => w.value);
      expect(flags.take(3).toList(), [false, true, false]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
