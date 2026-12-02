import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:user_app/features/auth/presentation/screens/login_screen.dart';

void main() {
  testWidgets('buyer can reach phone, Google and Facebook on a narrow screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: LoginScreen(checkout: true)),
      ),
    );
    expect(find.byType(TextField), findsNWidgets(2));
    for (final label in ['Google', 'Facebook']) {
      final button = find.textContaining(label);
      await tester.ensureVisible(button);
      expect(button.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
