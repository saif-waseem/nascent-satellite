import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/permissions_provider.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/features/settings/data/staff_repository.dart';
import 'package:pos_app/features/staff/data/attendance_repository.dart';
import 'package:pos_app/features/staff/presentation/screens/attendance_screen.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Records extends Fake implements AttendanceRepository {
  int starts = 0, ends = 0;
  @override
  Future<void> checkIn(AttendanceModel attendance) async {
    starts++;
  }

  @override
  Future<void> checkOut(String tenantId, String id, DateTime time) async {
    ends++;
  }
}

void main() {
  for (final leaving in [false, true]) {
    testWidgets(
      'No PIN: cancel and dismiss never record ${leaving ? 'check-out' : 'check-in'}',
      (tester) async {
        SharedPreferences.setMockInitialValues({'tenant_id': 'shop'});
        final prefs = await SharedPreferences.getInstance();
        final employee = StaffMemberModel(
          id: 's',
          name: 'demo',
          roleName: 'cashier',
          tenantId: 'shop',
          createdAt: DateTime(2025),
        );
        final repo = Records();
        final scope = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            staffListProvider(
              'shop',
            ).overrideWith((ref) => Stream.value([employee])),
            attendanceRepositoryProvider.overrideWithValue(repo),
            activeAttendanceProvider((
              tenantId: 'shop',
              staffId: 's',
            )).overrideWith(
              (ref) async => leaving
                  ? AttendanceModel(
                      id: 'a',
                      staffId: 's',
                      staffName: 'demo',
                      tenantId: 'shop',
                      checkIn: DateTime(2025),
                    )
                  : null,
            ),
          ],
        );
        addTearDown(scope.dispose);
        scope.read(currentStaffProvider.notifier).set(employee);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: const MaterialApp(home: AttendanceScreen()),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String text) async {
          await tester.tap(find.text(text));
          await tester.pumpAndSettle();
        }

        final action = leaving ? 'تسجيل انصراف' : 'تسجيل حضور';
        await tap(action);
        await tap('إلغاء');
        await tap(action);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
        expect(repo.starts + repo.ends, 0);
        await tap(action);
        await tap('تأكيد');
        expect(repo.starts, leaving ? 0 : 1);
        expect(repo.ends, leaving ? 1 : 0);
      },
    );
  }
}
