part of 'attendance_repository.dart';

// Old POS versions wrote a single preference and queued generic Firestore
// writes. Only acknowledge a queue entry after confirming its original ID.
extension LegacyAttendance on AttendanceRepository {
  Future<void> recover(String shop, SharedPreferences prefs) {
    _plan(shop);
    return _recovering ??= _recover(shop, prefs)
        .then((_) {
          if (_needsReview && !_writes.isClosed) _writes.add(null);
          _needsReview = false;
        })
        .whenComplete(() {
          _recovering = null;
        });
  }

  Future<void> _recover(String shop, SharedPreferences prefs) async {
    const key = 'active_attendance_record';
    final local = _plan(shop).effectivePosTier == 'A';
    final queue = LocalDbService.getBox<SyncQueueItem>('sync_queue');
    final pending =
        queue.values
            .where(
              (i) =>
                  i.collectionPath.startsWith('attendance/') &&
                  (i.data['tenantId'] ?? i.data['_queueTenant']) == shop,
            )
            .toList()
          ..sort((a, b) {
            final order = a.createdAt.compareTo(b.createdAt);
            return order != 0
                ? order
                : a.action.index.compareTo(b.action.index);
          });
    final raw = local ? prefs.getString(key) : null;
    AttendanceModel? cached;
    if (raw != null) {
      try {
        final data = jsonDecode(raw) as AttendanceRow;
        if (data['tenantId'] == shop) {
          cached = AttendanceRepository.decode(shop, data);
        }
      } catch (_) {
        /* A malformed hint is never proof of a clock-in. */
      }
    }
    if (pending.isEmpty && cached == null) return;
    final rows = {
      for (final r in await getAttendanceHistory(shop, null)) r.id: r,
    };
    Future<void> start(AttendanceModel record) async {
      final existing = rows[record.id];
      if (existing != null) {
        if (existing.staffId != record.staffId ||
            !existing.checkIn.isAtSameMomentAs(record.checkIn)) {
          throw StateError('تعارض في سجل الحضور القديم');
        }
        return;
      }
      if (_writes.isClosed ||
          record.checkOut != null ||
          rows.values.any(
            (r) => r.staffId == record.staffId && r.checkOut == null,
          )) {
        throw StateError('راجع سجل الحضور القديم');
      }
      if (local) {
        await AttendanceRepository._box.put('$shop/${record.id}', record);
        await AttendanceRepository._box.flush();
      } else {
        await _submit(shop, 'checkIn', record.toJson());
      }
      rows[record.id] = record;
    }

    for (final item in pending) {
      if (_writes.isClosed ||
          item.collectionPath != 'attendance/${item.id}' ||
          item.data['id'] != item.id ||
          (item.data['_queueTenant'] ?? shop) != shop) {
        throw StateError('راجع بيانات الدوام المعلقة');
      }
      if (item.action == SyncAction.create) {
        await start(AttendanceRepository.decode(shop, item.data));
      } else if (item.action == SyncAction.update) {
        if (rows[item.id] == null && cached?.id == item.id) {
          await start(cached!);
        }
        final old = rows[item.id];
        final time = DateTime.tryParse(item.data['checkOut'].toString());
        if (old == null ||
            time == null ||
            (old.checkOut != null && !old.checkOut!.isAtSameMomentAs(time))) {
          throw StateError('تعذر مطابقة الانصراف القديم مع سجل الحضور');
        }
        if (old.checkOut == null) {
          await checkOut(shop, item.id, time);
          if (local) await AttendanceRepository._box.flush();
          rows[item.id] = old.copyWith(checkOut: time);
        }
      } else {
        throw StateError('حركة دوام غير معروفة');
      }
      await item.delete();
    }
    if (cached != null && prefs.getString(key) == raw) {
      await start(cached);
      if (prefs.getString(key) == raw) await prefs.remove(key);
    }
  }
}
