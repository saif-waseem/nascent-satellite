// Run through scripts/Test-StaffEmulator.ps1 -WithCashier only.
import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:http/http.dart' as http;
import 'package:pos_app/features/settings/data/staff_repository.dart';
import 'package:pos_app/features/staff/data/attendance_repository.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  const url = 'http://127.0.0.1:38974';
  const shop = 'integration';
  test(
    'D owner setup, live checkout by a second seat and tenant safeguards',
    () async {
      expect(const String.fromEnvironment('SUPABASE_URL'), url);
      expect(const String.fromEnvironment('SUPABASE_ANON_KEY'), 'local-only');
      FlutterSecureStorage.setMockInitialValues({'seat_key_pos': '1' * 64});
      final plan = TenantModel(
        id: shop,
        name: 'Test',
        adminIds: [],
        createdAt: DateTime(2026),
        isActive: true,
        isPosEnabled: true,
        posTier: 'D',
      );
      final staff = StaffRepository(plan);
      final grant = await DeviceSeat.staff(shop, {
        'op': 'issue',
      }, ownerToken: 'owner-fixture');
      await staff.setupManager(shop, grant['code'], 'مدير تجريبي', '2359');
      final manager = (await staff.watchStaff(shop).first).single;
      expect(manager.tenantId, shop);
      expect(manager.name, 'مدير تجريبي');
      await expectLater(
        staff.setupManager(shop, grant['code'], 'Duplicate', '2359'),
        throwsStateError,
      );
      final repo = AttendanceRepository(plan);
      addTearDown(repo.dispose);
      final connected = Completer<void>(),
          opened = Completer<AttendanceModel>(),
          closed = Completer<AttendanceModel>();
      var empty = 0;
      final sub = repo.watch(shop).listen((rows) {
        if (rows.isEmpty) {
          // Initial read and catch-up immediately after joining the socket.
          if (++empty == 2) connected.complete();
        } else if (rows.single.checkOut == null) {
          if (!opened.isCompleted) opened.complete(rows.single);
        } else if (!closed.isCompleted) {
          closed.complete(rows.single);
        }
      });
      addTearDown(sub.cancel);
      const limit = Duration(seconds: 8);
      await connected.future.timeout(limit);
      final entry = AttendanceModel(
        tenantId: shop,
        id: '',
        staffId: manager.id,
        staffName: 'Ignored client value',
        checkIn: DateTime.utc(2026, 12, 28, 9),
      );
      await repo.checkIn(entry);
      final active = await opened.future.timeout(limit);
      expect(active.staffName, manager.name);
      final end = DateTime.utc(2026, 12, 28, 15);
      Future<int> send(
        String device,
        String op,
        Map<String, dynamic> row,
      ) async {
        final response = await http.post(
          Uri.parse('$url/functions/v1/pos-staff'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'op': op,
            'action': 'staff',
            'tenant': shop,
            'module': 'pos',
            'device': device * 64,
            'table': 'attendance',
            'row': row,
          }),
        );
        return response.statusCode;
      }

      final checkout = active.copyWith(checkOut: end).toJson();
      expect(await send('3', 'checkOut', checkout), 403);
      expect(
        await send('2', 'checkIn', entry.copyWith(id: 'duplicate').toJson()),
        409,
      );
      expect(await send('2', 'checkOut', checkout), 200);
      expect((await closed.future.timeout(limit)).checkOut, end);
      expect(await repo.getActiveAttendance(shop, manager.id), isNull);
      expect(
        (await repo.getAttendanceHistory(shop, null)).single.id,
        active.id,
      );
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
