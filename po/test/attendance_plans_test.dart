import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/core/models/sync_queue_item.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/local_books.dart';
import 'package:hive_ce/hive.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pos_app/features/staff/data/attendance_repository.dart';
import 'package:shared_models/shared_models.dart';

TenantModel plan(String tier) => TenantModel(
  id: 'shop',
  name: 'test',
  adminIds: [],
  createdAt: DateTime(2025),
  posTier: tier,
  isPosEnabled: true,
  isActive: true,
);
final start = DateTime(2026, 1, 2);
final entry = AttendanceModel(
  tenantId: 'shop',
  id: 'one',
  staffId: 's',
  staffName: 'employee',
  checkIn: start,
);
Never unexpected(Object x, [Object? y]) =>
    throw AssertionError('Unexpected path $x');

class Primary extends Fake implements LocalBooks {
  AttendanceRow? row;
  bool offline = false;
  @override
  Future<void> punch(AttendanceRow data) async {
    if (offline) throw const SocketException('offline');
    row = data;
  }

  @override
  Future<List<T>> list<T>(
    String collection,
    T Function(AttendanceRow) decode,
  ) async {
    expect(collection, 'attendance');
    return [if (row != null) decode(row!)];
  }

  @override
  Stream<List<T>> watch<T>(
    String collection,
    T Function(AttendanceRow) decode,
  ) => list(collection, decode).asStream();
  @override
  Future<T?> get<T>(
    String collection,
    String id,
    T Function(AttendanceRow) decode,
  ) async => row?['id'] == id ? decode(row!) : null;
}

void main() {
  test(
    'A reconciles legacy queue once, with no resurrection from preferences',
    () async {
      final repo = AttendanceRepository(
        plan('A'),
        books: unexpected,
        call: unexpected,
        events: unexpected,
      );
      addTearDown(repo.dispose);
      final prefs = await SharedPreferences.getInstance();
      const key = 'active_attendance_record';
      final snapshot = jsonEncode(entry.toJson());
      await prefs.setString(key, snapshot);
      final queue = Hive.box<SyncQueueItem>('sync_queue');
      final end = start.add(const Duration(hours: 5));
      await queue.addAll([
        SyncQueueItem(
          id: 'one',
          collectionPath: 'attendance/one',
          createdAt: start,
          action: SyncAction.create,
          data: entry.toJson(),
        ),
        SyncQueueItem(
          id: 'one',
          collectionPath: 'attendance/one',
          createdAt: end,
          action: SyncAction.update,
          data: {
            'id': 'one',
            'checkOut': end.toIso8601String(),
            '_queueTenant': 'shop',
          },
        ),
        SyncQueueItem(
          id: 'other',
          collectionPath: 'attendance/other',
          createdAt: start,
          action: SyncAction.create,
          data: entry.copyWith(id: 'other', tenantId: 'other').toJson(),
        ),
        SyncQueueItem(
          id: 'unknown',
          collectionPath: 'attendance/unknown',
          createdAt: end,
          action: SyncAction.update,
          data: {'id': 'unknown', 'checkOut': end.toIso8601String()},
        ),
      ]);
      await Future.wait([
        repo.recover('shop', prefs),
        repo.recover('shop', prefs),
      ]);
      expect(queue.length, 2);
      expect(prefs.containsKey(key), isFalse);
      await prefs.setString(key, snapshot);
      await repo.recover('shop', prefs);
      expect(
        (await repo.getAttendanceHistory('shop', null)).single.checkOut,
        end,
      );
      await prefs.setString(
        key,
        jsonEncode(entry.copyWith(id: 'next').toJson()),
      );
      await repo.recover('shop', prefs);
      expect((await repo.getActiveAttendance('shop', 's'))!.id, 'next');
    },
  );
  test(
    'B preserves pending data while offline then confirms with original id',
    () async {
      final lan = Primary()..offline = true;
      final repo = AttendanceRepository(
        plan('B'),
        books: (_) => lan,
        call: unexpected,
        events: unexpected,
      );
      addTearDown(repo.dispose);
      final prefs = await SharedPreferences.getInstance();
      final queue = Hive.box<SyncQueueItem>('sync_queue');
      await queue.add(
        SyncQueueItem(
          id: 'one',
          collectionPath: 'attendance/one',
          createdAt: start,
          action: SyncAction.create,
          data: entry.toJson(),
        ),
      );
      await expectLater(
        repo.recover('shop', prefs),
        throwsA(isA<SocketException>()),
      );
      expect(queue.length, 1);
      lan.offline = false;
      await repo.recover('shop', prefs);
      expect(lan.row!['id'], 'one');
      expect(queue.isEmpty, isTrue);
    },
  );
  test(
    'D confirms a lost receipt without re-posting, keeps an unmatched checkout',
    () async {
      final calls = <String>[];
      final repo = AttendanceRepository(
        plan('D'),
        books: unexpected,
        events: unexpected,
        call: (shop, req) async {
          calls.add(req['op']);
          return {
            'saved': true,
            'rows': [entry.toJson()],
          };
        },
      );
      addTearDown(repo.dispose);
      final prefs = await SharedPreferences.getInstance();
      final queue = Hive.box<SyncQueueItem>('sync_queue');
      await queue.addAll([
        SyncQueueItem(
          id: 'one',
          collectionPath: 'attendance/one',
          createdAt: start,
          action: SyncAction.create,
          data: entry.toJson(),
        ),
        SyncQueueItem(
          id: 'missing',
          collectionPath: 'attendance/missing',
          createdAt: start,
          action: SyncAction.update,
          data: {
            'id': 'missing',
            'checkOut': start.toIso8601String(),
            '_queueTenant': 'shop',
          },
        ),
      ]);
      await expectLater(repo.recover('shop', prefs), throwsStateError);
      expect(queue.values.single.id, 'missing');
      expect(calls, ['list']);
    },
  );

  setUpAll(() {
    Hive.registerAdapter(AttendanceModelAdapter());
    Hive.registerAdapter(SyncActionAdapter());
    Hive.registerAdapter(SyncQueueItemAdapter());
    Hive.registerAdapter(StaffMemberModelAdapter());
  });
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('clock-test-');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    await Hive.openBox<SyncQueueItem>('sync_queue');
    await Hive.openBox<AttendanceModel>('attendance');
    final staff = await Hive.openBox<StaffMemberModel>('staff');
    await staff.put(
      'shop/s',
      StaffMemberModel(
        id: 's',
        tenantId: 'shop',
        name: 's',
        roleName: 'cashier',
        createdAt: start,
      ),
    );
  });
  test(
    'A persists locally between restarts and rejects duplicate starts and ends',
    () async {
      final repo = AttendanceRepository(
        plan('A'),
        books: unexpected,
        call: unexpected,
        events: unexpected,
      );
      addTearDown(repo.dispose);
      final results = await Future.wait(
        List.generate(
          2,
          (_) => repo
              .checkIn(entry)
              .then((_) => true, onError: (Object e) => false),
        ),
      );
      expect(results, unorderedEquals([false, true]));
      await Hive.box<AttendanceModel>('attendance').close();
      await Hive.openBox<AttendanceModel>('attendance');
      final open = (await repo.getActiveAttendance('shop', 's'))!;
      expect(open.staffName, 's');
      await expectLater(
        repo.checkOut(
          'shop',
          open.id,
          start.subtract(const Duration(seconds: 1)),
        ),
        throwsStateError,
      );
      await expectLater(
        repo.checkOut('wrong', open.id, start),
        throwsStateError,
      );
      await repo.checkOut('shop', open.id, start);
      await expectLater(
        repo.checkOut('shop', open.id, start),
        throwsStateError,
      );
      expect(await repo.getActiveAttendance('shop', 's'), isNull);
      await expectLater(
        repo.checkIn(entry.copyWith(staffId: 'x')),
        throwsStateError,
      );
    },
  );
  test('Shared feed updates dashboard and history without reopening', () async {
    final repo = AttendanceRepository(
      plan('A'),
      books: unexpected,
      call: unexpected,
      events: unexpected,
    );
    final scope = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        attendanceRepositoryProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(() {
      scope.dispose();
      repo.dispose();
    });
    final provider = activeAttendanceProvider((tenantId: 'shop', staffId: 's'));
    final seen = Completer<AttendanceModel>();
    scope.listen(provider, (_, next) {
      final value = next.asData?.value;
      if (value != null && !seen.isCompleted) seen.complete(value);
    });
    expect(await scope.read(provider.future), isNull);
    await repo.checkIn(entry);
    final open = await seen.future.timeout(const Duration(seconds: 3));
    final closed = Completer<void>();
    scope.listen(attendanceHistoryProvider((tenantId: 'shop', staffId: 's')), (
      _,
      next,
    ) {
      if (next.asData?.value.single.checkOut != null && !closed.isCompleted) {
        closed.complete();
      }
    });
    await repo.checkOut('shop', open.id, start);
    await closed.future.timeout(const Duration(seconds: 3));
    expect(await scope.read(provider.future), isNull);
  });
  test(
    'All days including midnight, no hundred-row cap, no other tenants',
    () async {
      final repo = AttendanceRepository(
        plan('A'),
        books: unexpected,
        call: unexpected,
        events: unexpected,
      );
      addTearDown(repo.dispose);
      final box = Hive.box<AttendanceModel>('attendance');
      await box.putAll({
        for (int i = 0; i < 105; i++)
          'shop/$i': entry.copyWith(id: '$i', checkOut: start),
        'other/1': entry.copyWith(tenantId: 'other'),
        'shop/tomorrow': entry.copyWith(
          id: 'tomorrow',
          checkIn: DateTime(2026, 1, 3),
        ),
      });
      expect(await repo.getDailyAttendance('shop', start), hasLength(105));
      expect(
        (await repo.getAttendanceHistory('shop', null)).first.id,
        'tomorrow',
      );
    },
  );
  for (final tier in ['B', 'C_MONTHLY']) {
    test(
      '$tier only uses primary and never confirms disconnected writes',
      () async {
        final lan = Primary();
        final repo = AttendanceRepository(
          plan(tier),
          books: (_) => lan,
          call: unexpected,
          events: unexpected,
        );
        addTearDown(repo.dispose);
        await repo.checkIn(entry);
        final id = (await repo.watch('shop').first).single.id;
        lan.offline = true;
        await expectLater(
          repo.checkOut('shop', id, start),
          throwsA(isA<SocketException>()),
        );
        expect((await repo.getActiveAttendance('shop', 's'))!.id, id);
        lan.offline = false;
        await repo.checkOut('shop', id, start);
        expect(
          (await repo.getDailyAttendance('shop', start)).single.checkOut,
          start,
        );
        expect(Hive.box<AttendanceModel>('attendance').isEmpty, isTrue);
      },
    );
  }
  test(
    'D fetches deltas on signal, and only trusts the licensed service',
    () async {
      final events = StreamController<void>.broadcast();
      final calls = <String>[];
      AttendanceRow? data;
      int rev = 0;
      final repo = AttendanceRepository(
        plan('D'),
        books: unexpected,
        events: (topic) {
          expect(topic, 'pos-clock-abc');
          return events.stream;
        },
        call: (shop, req) async {
          expect(shop, 'shop');
          expect(req['table'], 'attendance');
          final op = req['op'];
          calls.add('$op/${req['since']}');
          if (op == 'checkIn') {
            data = req['row'];
            rev++;
          }
          if (op == 'checkOut') {
            data = {...data!, 'checkOut': req['row']['checkOut']};
            rev++;
          }
          return {
            'saved': true,
            'revision': rev,
            'topic': 'pos-clock-abc',
            'rows': [if (data != null && req['since'] != rev) data],
          };
        },
      );
      addTearDown(() async {
        repo.dispose();
        await events.close();
      });
      final stream = StreamIterator(
        repo.watch('shop').timeout(const Duration(seconds: 3)),
      );
      addTearDown(stream.cancel);
      await stream.moveNext();
      expect(stream.current, isEmpty);
      await repo.checkIn(entry);
      await stream.moveNext();
      final id = stream.current.single.id;
      events.add(null);
      await stream.moveNext();
      expect(stream.current.single.id, id);
      await repo.checkOut('shop', id, start);
      await stream.moveNext();
      expect(stream.current.single.checkOut, start);
      data = entry.toJson();
      rev++;
      events.add(null);
      await stream.moveNext();
      expect(stream.current, hasLength(2));
      expect(
        calls,
        containsAll([
          'list/0',
          'list/1',
          'list/2',
          'checkIn/null',
          'checkOut/null',
        ]),
      );
      await stream.cancel();
      expect(events.hasListener, isFalse);
      expect(Hive.box<AttendanceModel>('attendance').isEmpty, isTrue);
    },
  );
  test(
    'No fallback for wrong store, disabled, expired, missing plan or lost service',
    () async {
      for (final t in [
        null,
        plan('D').copyWith(isActive: false),
        plan('B').copyWith(isPosEnabled: false),
        plan('A').copyWith(posExpiryDate: DateTime(2000)),
      ]) {
        final repo = AttendanceRepository(
          t,
          books: unexpected,
          call: unexpected,
          events: unexpected,
        );
        await expectLater(repo.checkIn(entry), throwsStateError);
        repo.dispose();
      }
      final repo = AttendanceRepository(
        plan('D'),
        call: (_, req) async => throw StateError('offline'),
        books: unexpected,
        events: unexpected,
      );
      await expectLater(repo.watch('shop').first, throwsStateError);
      await expectLater(
        repo.getAttendanceHistory('shop', null),
        throwsStateError,
      );
      await expectLater(repo.checkIn(entry), throwsStateError);
      expect(
        () => AttendanceRepository.decode('other', entry.toJson()),
        throwsStateError,
      );
      repo.dispose();
    },
  );
}
