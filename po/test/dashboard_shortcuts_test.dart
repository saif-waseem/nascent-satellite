import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/features/common/presentation/widgets/dashboard_shortcuts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('RTL drag persists per staff without exposing hidden shortcuts', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'one': <String>['a', 'hidden', 'b'],
    });
    final prefs = await SharedPreferences.getInstance();
    int taps = 0;
    Widget screen(String user) => MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: SingleChildScrollView(
            child: DashboardShortcuts(
              key: ValueKey(user),
              storageKey: user,
              preferences: prefs,
              isMobile: true,
              cards: {
                for (final id in ['a', 'b', 'c'])
                  id: TextButton(onPressed: () => taps++, child: Text(id)),
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(screen('one'));
    await tester.tap(find.text('ترتيب الأيقونات'));
    await tester.pump();
    final start = tester.getCenter(find.byKey(const ValueKey('a')));
    final end = tester.getCenter(find.byKey(const ValueKey('b')));
    final gesture = await tester.startGesture(start);
    await gesture.moveTo(start + (end - start) * .2);
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.tap(find.text('حفظ الترتيب'));
    await tester.pumpAndSettle();
    expect(prefs.getStringList('one'), ['b', 'hidden', 'a', 'c']);
    expect(taps, 0);
    await tester.pumpWidget(screen('two'));
    expect(
      tester.getCenter(find.text('a')).dx,
      greaterThan(tester.getCenter(find.text('b')).dx),
    );
    await tester.pumpWidget(screen('one'));
    expect(
      tester.getCenter(find.text('b')).dx,
      greaterThan(tester.getCenter(find.text('a')).dx),
    );
    expect(find.text('hidden'), findsNothing);
    await tester.tap(find.text('a'));
    expect(taps, 1);
  });
}
