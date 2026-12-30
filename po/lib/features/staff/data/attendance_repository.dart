import '../../../core/providers/network_provider.dart';
import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/models/sync_queue_item.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:gd_lan/local_books.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:realtime_client/realtime_client.dart';
import 'package:shared_models/shared_models.dart';
import 'package:uuid/uuid.dart';
import '../../../core/providers/tenant_provider.dart';
import '../../../core/services/local_db_service.dart';
import '../../settings/data/staff_repository.dart' show StaffCall;

part 'legacy_attendance.dart';

typedef AttendanceRow = Map<String, dynamic>;
typedef AttendanceRecords = List<AttendanceModel>;

Stream<void> _changes(String topic) {
  final client = RealtimeClient(
    DeviceSeat.realtimeEndpoint,
    params: {'apikey': DeviceSeat.realtimeKey},
  );
  late final StreamController<void> controller;
  void notify() {
    if (!controller.isClosed) controller.add(null);
  }

  final channel = client.channel(topic);
  controller = StreamController<void>(
    onListen: () {
      channel
          .onBroadcast(event: 'changed', callback: (_) => notify())
          .subscribe((status, error) {
            if (status == RealtimeSubscribeStatus.subscribed) notify();
          });
    },
    onCancel: () async {
      try {
        await client.removeChannel(channel);
      } finally {
        await client.disconnect();
      }
    },
  );
  return controller.stream;
}

class AttendanceRepository {
  final TenantModel? tenant;
  final StaffCall call;
  final LocalBooks Function(String) books;
  final Stream<void> Function(String) events;
  Future<void>? _recovering;
  bool _needsReview = false;
  bool get needsReview => _needsReview;
  final _writes = StreamController<void>.broadcast();

  AttendanceRepository(
    this.tenant, {
    this.books = LocalBooks.new,
    this.call = DeviceSeat.staff,
    this.events = _changes,
  });
  void dispose() {
    _writes.close();
  }

  TenantModel _plan(String shop) {
    final t = tenant;
    if (t == null ||
        shop.isEmpty ||
        t.id != shop ||
        !t.isActive ||
        !t.isPosEnabled ||
        t.isPosSubscriptionExpiredBeyondGrace) {
      throw StateError('تحقق من المتجر واشتراك الكاشير');
    }
    return t;
  }

  static AttendanceModel decode(String shop, AttendanceRow row) {
    if (row['tenantId'] != shop || row['checkIn'] == null) {
      throw StateError('سجل حضور غير صالح');
    }
    final r = AttendanceModel.fromJson(row);
    if (r.id.isEmpty ||
        r.staffId.isEmpty ||
        r.checkOut?.isBefore(r.checkIn) == true) {
      throw StateError('بيانات الدوام غير صالحة');
    }
    return r;
  }

  static AttendanceRecords _sorted(Iterable<AttendanceModel> rows) =>
      rows.toList()..sort((a, b) => b.checkIn.compareTo(a.checkIn));
  static AttendanceRecords day(AttendanceRecords rows, DateTime date) {
    final start = DateTime(date.year, date.month, date.day);
    final end = DateTime(date.year, date.month, date.day + 1);
    return rows
        .where((r) => !r.checkIn.isBefore(start) && r.checkIn.isBefore(end))
        .toList();
  }

  static AttendanceModel? active(AttendanceRecords rows, String staff) {
    final open = rows.where((r) => r.staffId == staff && r.checkOut == null);
    if (open.length > 1) {
      throw StateError("راجع تكرار سجلات الحضور المفتوحة");
    }
    return open.firstOrNull;
  }

  static AttendanceRecords history(AttendanceRecords rows, String? staff) =>
      staff == null ? rows : rows.where((r) => r.staffId == staff).toList();

  Future<AttendanceRow> _cloud(
    String shop,
    String op, {
    int? since,
    AttendanceRow? row,
  }) async {
    if (!_plan(shop).isPosCloudAllowed) {
      throw StateError('الدوام السحابي غير متاح');
    }
    final pending = call(shop, {
      'table': 'attendance',
      'op': op,
      'since': ?since,
      'row': ?row,
    });
    final result = await (op == 'list'
        ? pending.timeout(const Duration(seconds: 4))
        : pending);
    if (result['saved'] != true) throw StateError('تعذر تأكيد العملية');
    return result;
  }

  // Broadcast messages are hints only. Never apply values from a public channel.
  Stream<AttendanceRecords> _watchCloud(String shop) {
    final cache = <String, AttendanceModel>{};
    int? revision;
    String? topic;
    bool busy = false, again = false, stopped = false;
    StreamSubscription<void>? hints, writes;
    Timer? timer;
    late final StreamController<AttendanceRecords> out;
    Future<void> refresh() async {
      if (stopped) return;
      if (busy) {
        again = true;
        return;
      }
      busy = true;
      try {
        do {
          again = false;
          final data = await _cloud(shop, 'list', since: revision);
          if (stopped) return;
          final next = data['revision'] as int;
          final name = data['topic'] as String;
          final delta = (data['rows'] as List)
              .cast<AttendanceRow>()
              .map((row) => decode(shop, row))
              .toList();
          if (topic != null && topic != name && revision != null) {
            revision = null;
            again = true;
            continue;
          }
          if (revision == null || next < revision!) cache.clear();
          for (final row in delta) {
            cache[row.id] = row;
          }
          revision = next;
          out.add(_sorted(cache.values));
          if (topic != name) {
            await hints?.cancel();
            if (stopped) return;
            hints = events(name).listen(
              (_) => refresh(),
              onError: (Object _) {
                /* periodic catch-up */
              },
            );
            topic = name;
          }
        } while (again && !stopped);
      } catch (e, s) {
        if (!stopped) out.addError(e, s);
      } finally {
        busy = false;
      }
    }

    out = StreamController<AttendanceRecords>(
      onListen: () {
        writes = _writes.stream.listen((_) => refresh());
        timer = Timer.periodic(const Duration(minutes: 2), (_) => refresh());
        refresh();
      },
      onCancel: () async {
        stopped = true;
        timer?.cancel();
        await writes?.cancel();
        await hints?.cancel();
      },
    );
    return out.stream;
  }

  static Box<AttendanceModel> get _box =>
      LocalDbService.getBox<AttendanceModel>('attendance');
  AttendanceRecords _local(String shop) =>
      _sorted(_box.values.where((r) => r.tenantId == shop));
  Stream<AttendanceRecords> watch(String shop) {
    final plan = _plan(shop);
    if (plan.isPosCloudAllowed) return _watchCloud(shop);
    if (plan.usesPosLanMaster) {
      return books(
        shop,
      ).watch('attendance', (row) => decode(shop, row)).map(_sorted);
    }
    late final StreamController<AttendanceRecords> controller;
    StreamSubscription? sub;
    controller = StreamController<AttendanceRecords>(
      onListen: () {
        sub = _box.watch().listen((e) {
          if (e.key.toString().startsWith('$shop/')) {
            controller.add(_local(shop));
          }
        });
        controller.add(_local(shop));
      },
      onCancel: () async {
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  Future<AttendanceRecords> getAttendanceHistory(
    String shop,
    String? staff,
  ) async {
    final plan = _plan(shop);
    if (plan.isPosCloudAllowed) {
      final data = await _cloud(shop, 'list');
      return history(
        _sorted(
          (data['rows'] as List).cast<AttendanceRow>().map(
            (row) => decode(shop, row),
          ),
        ),
        staff,
      );
    }
    if (plan.usesPosLanMaster) {
      return history(
        _sorted(
          await books(shop).list('attendance', (row) => decode(shop, row)),
        ),
        staff,
      );
    }
    return history(_local(shop), staff);
  }

  Future<AttendanceRecords> getDailyAttendance(
    String shop,
    DateTime date,
  ) async => day(await getAttendanceHistory(shop, null), date);
  Future<AttendanceModel?> getActiveAttendance(
    String shop,
    String staff,
  ) async => active(await getAttendanceHistory(shop, staff), staff);

  Future<void> _submit(String shop, String op, AttendanceRow row) async {
    final plan = _plan(shop);
    if (plan.usesPosLanMaster) {
      await books(shop).punch(row);
    } else {
      try {
        await _cloud(shop, op, row: row);
      } finally {
        if (!_writes.isClosed) _writes.add(null);
      }
    }
  }

  Future<void> checkIn(AttendanceModel attendance) async {
    final shop = attendance.tenantId;
    final plan = _plan(shop);
    final record = attendance.copyWith(id: const Uuid().v4());
    if (record.checkOut != null || record.staffId.isEmpty) {
      throw StateError('تحقق من بيانات الحضور');
    }
    if (plan.usesPosLanMaster || plan.isPosCloudAllowed) {
      return _submit(shop, 'checkIn', record.toJson());
    }
    final person = LocalDbService.getBox<StaffMemberModel>('staff').values
        .where(
          (s) => s.tenantId == shop && s.id == record.staffId && s.isActive,
        )
        .firstOrNull;
    if (person == null) throw StateError('الموظف غير متاح');
    if (_box.values.any(
      (r) =>
          r.tenantId == shop &&
          r.staffId == record.staffId &&
          r.checkOut == null,
    )) {
      throw StateError('سُجّل الحضور مسبقاً');
    }
    await _box.put(
      '$shop/${record.id}',
      record.copyWith(staffName: person.name),
    );
  }

  Future<void> checkOut(String shop, String id, DateTime time) async {
    final plan = _plan(shop);
    if (plan.isPosCloudAllowed) {
      final current = (await getAttendanceHistory(
        shop,
        null,
      )).where((r) => r.id == id).singleOrNull;
      _validateClose(current, shop, time);
      return _submit(shop, 'checkOut', {
        'tenantId': shop,
        'id': id,
        'staffId': current!.staffId,
        'checkOut': time.toIso8601String(),
      });
    }
    if (plan.usesPosLanMaster) {
      final row = await books(
        shop,
      ).get<AttendanceRow>('attendance', id, (r) => r);
      _validateClose(row == null ? null : decode(shop, row), shop, time);
      return _submit(shop, 'checkOut', {
        ...row!,
        'checkOut': time.toIso8601String(),
      });
    }
    final key = '$shop/$id';
    final current = _box.get(key);
    _validateClose(current, shop, time);
    await _box.put(key, current!.copyWith(checkOut: time));
  }

  void _validateClose(AttendanceModel? r, String shop, DateTime time) {
    if (r == null ||
        r.tenantId != shop ||
        r.checkOut != null ||
        time.isBefore(r.checkIn)) {
      throw StateError('تحقق من الحضور ووقت الانصراف');
    }
  }
}

final attendanceRepositoryProvider = Provider((ref) {
  final repo = AttendanceRepository(ref.watch(tenantProvider).asData?.value);
  ref.onDispose(repo.dispose);
  return repo;
});
final attendanceFeedProvider = StreamProvider.autoDispose
    .family<AttendanceRecords, String>((ref, shop) {
      final repo = ref.watch(attendanceRepositoryProvider);
      if (ref.watch(tenantProvider).value?.isPosCloudAllowed == true &&
          !ref.watch(networkAvailableProvider)) {
        return Stream<AttendanceRecords>.error(
          StateError('يلزم الاتصال لتحديث سجل الدوام'),
        );
      }
      final prefs = ref.watch(sharedPreferencesProvider);
      return repo
          .recover(shop, prefs)
          .catchError((Object _) {
            repo._needsReview = true;
          })
          .asStream()
          .asyncExpand((_) => repo.watch(shop));
    }, retry: (_, __) => null);
final dailyAttendanceProvider = FutureProvider.autoDispose
    .family<AttendanceRecords, ({String tenantId, DateTime date})>(
      (ref, args) async => AttendanceRepository.day(
        await ref.watch(attendanceFeedProvider(args.tenantId).future),
        args.date,
      ),
      retry: (_, __) => null,
    );
final activeAttendanceProvider = FutureProvider.autoDispose
    .family<AttendanceModel?, ({String tenantId, String staffId})>(
      (ref, args) async => AttendanceRepository.active(
        await ref.watch(attendanceFeedProvider(args.tenantId).future),
        args.staffId,
      ),
      retry: (_, __) => null,
    );
final attendanceHistoryProvider = FutureProvider.autoDispose
    .family<AttendanceRecords, ({String tenantId, String? staffId})>(
      (ref, args) async => AttendanceRepository.history(
        await ref.watch(attendanceFeedProvider(args.tenantId).future),
        args.staffId,
      ),
      retry: (_, __) => null,
    );
