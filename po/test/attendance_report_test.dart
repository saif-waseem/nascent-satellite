import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/core/providers/permissions_provider.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/features/reports/data/report_repository.dart';
import 'package:pos_app/features/reports/presentation/screens/reports_screen.dart';
import 'package:pos_app/features/settings/data/staff_repository.dart';
import 'package:pos_app/features/staff/data/attendance_repository.dart';
import 'package:pos_app/features/staff/data/shift_repository.dart';
import 'package:pos_app/features/staff/presentation/screens/attendance_screen.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final width in [320.0, 1024.0]) {
    testWidgets(
      'RTL attendance period, employee filter and overnight duration at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({'tenant_id': 'test'});
        final prefs = await SharedPreferences.getInstance();
        final now = DateTime.now();
        final date = DateUtils.dateOnly(now);
        final next = DateTime(date.year, date.month, date.day + 1);
        final person = StaffMemberModel(
          id: 's',
          name: 'موظف',
          roleName: 'manager',
          createdAt: date,
          tenantId: 'test',
        );
        final punch = AttendanceModel(
          id: 'a',
          tenantId: 'test',
          staffId: 's',
          staffName: 'موظف',
          checkIn: next.subtract(const Duration(hours: 1)),
        );
        final rows = [
          punch.copyWith(checkOut: next.add(const Duration(minutes: 30))),
          punch.copyWith(id: 'b', checkIn: date),
          punch.copyWith(id: 'c', staffName: 'غداً', checkIn: next),
          punch.copyWith(
            id: 'd',
            staffName: 'سابق',
            checkIn: DateTime(now.year, now.month, 0),
          ),
          punch.copyWith(id: 'e', staffName: 'آخر', staffId: 'other'),
        ];
        final report = BusinessReport(
          totalSales: 50,
          totalPurchases: 0,
          totalExpenses: 0,
          grossProfit: 50,
          netProfit: 50,
          salesCount: 1,
          onlineSales: 0,
          salesByStaff: {},
          salesByProduct: {},
          salesByCategory: {},
          salesTrend: {},
          profitTrend: {},
        );
        final repo = AttendanceRepository(null);
        final scope = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            permissionsProvider.overrideWithValue({
              PosPermission.viewReports,
              PosPermission.viewShifts,
            }),
            staffListProvider(
              'test',
            ).overrideWith((ref) => Stream.value([person])),
            attendanceRepositoryProvider.overrideWithValue(repo),
            attendanceFeedProvider(
              'test',
            ).overrideWith((ref) => Stream.value(rows)),
            shiftHistoryFutureProvider('test').overrideWith((ref) async => []),
            for (final id in [null, 's'])
              financialReportProvider(
                ReportParams(
                  tenantId: 'test',
                  start: DateTime(date.year, date.month),
                  end: DateTime(date.year, date.month, date.day, 23, 59, 59),
                  filterByStaffId: id,
                ),
              ).overrideWith((ref) async => report),
          ],
        );
        addTearDown(() {
          scope.dispose();
          repo.dispose();
        });
        scope.read(currentStaffProvider.notifier).set(person);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MaterialApp(
              builder: (_, child) => Directionality(
                textDirection: TextDirection.rtl,
                child: child!,
              ),
              home: const ReportsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('جميع الموظفين').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('موظف').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('تقرير الحضور والانصراف'));
        await tester.pumpAndSettle();
        expect(find.text('سجلات الحضور 2 • المفتوحة 1'), findsOneWidget);
        expect(find.text('الدوام المكتمل 1 ساعة و30 دقيقة'), findsOneWidget);
        expect(
          find.textContaining('${next.toString().substring(0, 10)} 00:30'),
          findsOneWidget,
        );
        expect(find.text('آخر'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('A restricted manager cannot open the general report via a direct route', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'tenant_id': 'test'});
    final scope = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        permissionsProvider.overrideWithValue({PosPermission.viewShifts}),
      ],
    );
    addTearDown(scope.dispose);
    scope
        .read(currentStaffProvider.notifier)
        .set(
          StaffMemberModel(
            tenantId: 'test',
            id: 's',
            name: 'S',
            roleName: 'manager',
            createdAt: DateTime(2026),
          ),
        );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          home: AttendanceHistoryScreen(
            periodStart: DateTime(2026),
            periodEnd: DateTime(2026),
          ),
        ),
      ),
    );
    expect(find.text('لا تملك صلاحية عرض هذا السجل'), findsOneWidget);
  });
}
