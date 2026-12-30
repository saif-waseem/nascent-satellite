import 'dart:convert';
import 'package:shared_models/shared_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/providers/tenant_provider.dart';
import '../../../core/services/firestore_rest_service.dart';
import '../../../core/services/local_db_service.dart';
import '../../../core/models/sync_queue_item.dart';

class ShiftRepository {
  final FirestoreRestService _restService;
  final SharedPreferences _prefs;

  ShiftRepository(this._restService, this._prefs);

  static const String _activeShiftKey = 'active_shift_session';
  static String _localKey(String tenant, String staff) =>
      '$_activeShiftKey/${Uri.encodeComponent(tenant)}/${Uri.encodeComponent(staff)}';

  Future<ShiftSessionModel?> getActiveShift(String tenantId, String staffId) async {
    try {
      final query = {
        'where': {
          'compositeFilter': {
            'op': 'AND',
            'filters': [
              {
                'fieldFilter': {
                  'field': {'fieldPath': 'tenantId'},
                  'op': 'EQUAL',
                  'value': {'stringValue': tenantId}
                }
              },
              {
                'fieldFilter': {
                  'field': {'fieldPath': 'staffId'},
                  'op': 'EQUAL',
                  'value': {'stringValue': staffId}
                }
              },
              {
                'fieldFilter': {
                  'field': {'fieldPath': 'status'},
                  'op': 'EQUAL',
                  'value': {'stringValue': 'open'}
                }
              }
            ]
          }
        },
        'limit': 1
      };

      final results = await _restService.runQuery('shift_sessions', query);
      
      if (results.isNotEmpty) {
        final shift = ShiftSessionModel.fromJson(results.first);
        await _cacheShift(shift);
        return shift;
      }
      
      // If server returns empty, check if we have a locally started shift
      return _getCachedShift(tenantId, staffId);
    } catch (e) {
      return _getCachedShift(tenantId, staffId);
    }
    return null;
  }

  Future<void> _cacheShift(ShiftSessionModel shift) async {
    await _prefs.setString(_localKey(shift.tenantId, shift.staffId), jsonEncode(shift.toJson()));
  }

  ShiftSessionModel? _getCachedShift(String tenantId, String staffId) {
    return cachedShift(_prefs, tenantId, staffId);
  }

  static ShiftSessionModel? cachedShift(SharedPreferences prefs, String tenantId, String staffId) {
    final data = prefs.getString(_localKey(tenantId, staffId)) ?? prefs.getString(_activeShiftKey);
    if (data == null) return null;
    try {
      final shift = ShiftSessionModel.fromJson(jsonDecode(data));
      if (shift.id.isNotEmpty && shift.tenantId == tenantId && shift.staffId == staffId && shift.status == 'open') {
        return shift;
      }
    } catch (_) {}
    return null;
  }

  Future<void> startShift(ShiftSessionModel shift) async {
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final newShift = shift.copyWith(id: id);
    final data = newShift.toJson()..['id'] = id;

    try {
      await _restService.setDocument('shift_sessions/$id', data);
    } catch (e) {
      // Offline: Add to sync queue
      await LocalDbService.addToSyncQueue(
        collectionPath: 'shift_sessions/$id',
        data: data,
        action: SyncAction.create,
      );
    }
    await _cacheShift(newShift);
  }

  Future<void> closeShift({
    required String tenantId,
    required String shiftId,
    required double actualCash,
    required double expectedCash,
    required Map<String, double> salesSummary,
  }) async {
    final data = {
      'status': 'closed',
      'endTime': DateTime.now().toIso8601String(),
      'closingBalanceActual': actualCash,
      'closingBalanceExpected': expectedCash,
      'salesSummary': salesSummary,
    };

    try {
      await _restService.setDocument('shift_sessions/$shiftId', data, isUpdate: true);
    } catch (e) {
      // Offline: Add to sync queue
      await LocalDbService.addToSyncQueue(
        collectionPath: 'shift_sessions/$shiftId',
        data: data..['id'] = shiftId,
        action: SyncAction.update,
      );
    }
    for (final key in _prefs.getKeys().where((k) => k == _activeShiftKey || k.startsWith('$_activeShiftKey/'))) {
      final data = _prefs.getString(key);
      if (data == null) continue;
      try {
        final row = jsonDecode(data);
        if (row is Map && row['tenantId'] == tenantId && row['id'] == shiftId) {
          await _prefs.remove(key);
        }
      } on FormatException {
        // An unrelated legacy entry is not ours to remove.
      }
    }
  }

  Future<List<ShiftSessionModel>> getShiftHistory(String tenantId, {int limit = 50}) async {
    if (tenantId.isEmpty) return [];
    final query = {
      'where': {
        'fieldFilter': {
          'field': {'fieldPath': 'tenantId'},
          'op': 'EQUAL',
          'value': {'stringValue': tenantId}
        }
      },
      'limit': limit
    };
    final results = await _restService.runQuery('shift_sessions', query);
    final list = results.map((d) => ShiftSessionModel.fromJson(d)).toList();
    list.sort((a, b) => b.startTime.compareTo(a.startTime));
    return list;
  }
}

final shiftRepositoryProvider = Provider((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return ShiftRepository(ref.watch(firestoreRestServiceProvider), prefs);
});

final shiftHistoryFutureProvider = FutureProvider.family<List<ShiftSessionModel>, String>((ref, tenantId) {
  final repo = ref.watch(shiftRepositoryProvider);
  return repo.getShiftHistory(tenantId);
});

String shiftRequirementKey(String tenant) => 'pos.requireShift/${Uri.encodeComponent(tenant)}';

final shiftRequiredProvider = Provider<bool>((ref) {
  final shop = ref.watch(tenantIdProvider);
  return shop.isNotEmpty &&
      (ref.watch(sharedPreferencesProvider).getBool(shiftRequirementKey(shop)) ?? false);
});

typedef ShiftOwner = ({String tenantId, String staffId});

final localShiftProvider = Provider.autoDispose.family<ShiftSessionModel?, ShiftOwner>((ref, owner) =>
    ShiftRepository.cachedShift(ref.watch(sharedPreferencesProvider), owner.tenantId, owner.staffId));

final activeShiftFutureProvider = FutureProvider.autoDispose.family<ShiftSessionModel?, ({String tenantId, String staffId})>((ref, args) {
  if (!ref.watch(shiftRequiredProvider)) return ref.watch(localShiftProvider(args));
  final repo = ref.watch(shiftRepositoryProvider);
  return repo.getActiveShift(args.tenantId, args.staffId);
});
