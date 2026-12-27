import 'package:gd_lan/local_books.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:uuid/uuid.dart';
import '../../../core/providers/tenant_provider.dart';
import '../../../core/services/firestore_rest_service.dart';
import '../../../core/services/local_db_service.dart';

final staffRepositoryProvider = Provider((ref) {
  final tenant = ref.watch(tenantProvider).asData?.value;
  return StaffRepository(
    tenant,
    cloud: tenant?.isPosCloudAllowed == true
        ? ref.watch(firestoreRestServiceProvider)
        : null,
  );
});

class StaffRepository {
  final TenantModel? tenant;
  final FirestoreRestService? cloud;
  final LocalBooks Function(String) books;

  StaffRepository(this.tenant, {this.cloud, this.books = LocalBooks.new});

  TenantModel _plan(String id) {
    final t = tenant;
    if (id.isEmpty ||
        t == null ||
        t.id != id ||
        !t.isActive ||
        !t.isPosEnabled ||
        t.isPosSubscriptionExpiredBeyondGrace) {
      throw StateError('تحقق من المتجر والاشتراك قبل إدارة الموظفين');
    }
    return t;
  }

  Stream<List<T>> _watch<T>(
    String id,
    String table,
    T Function(Map<String, dynamic>) decode,
    String Function(T) owner,
  ) async* {
    final plan = _plan(id);
    if (plan.usesPosLanMaster) {
      yield* books(id)
          .watch(table, decode)
          .map((rows) => rows.where((r) => owner(r) == id).toList());
    } else if (plan.isPosCloudAllowed) {
      final docs = await cloud!.runQuery(table, {
        'where': {
          'fieldFilter': {
            'field': {'fieldPath': 'tenantId'},
            'op': 'EQUAL',
            'value': {'stringValue': id},
          },
        },
      });
      yield docs.where((d) => d['tenantId'] == id).map(decode).toList();
    } else {
      final box = LocalDbService.getBox<T>(table);
      List<T> rows() => box.values.where((r) => owner(r) == id).toList();
      yield rows();
      yield* box.watch().map((_) => rows());
    }
  }

  Stream<List<StaffMemberModel>> watchStaff(String id) =>
      _watch<StaffMemberModel>(
        id,
        'staff',
        StaffMemberModel.fromJson,
        (s) => s.tenantId,
      );
  Stream<List<PosRoleModel>> watchRoles(String id) => _watch<PosRoleModel>(
    id,
    'roles',
    PosRoleModel.fromJson,
    (r) => r.tenantId,
  );

  Future<void> _write<T>(
    String shop,
    String table,
    String originalId,
    Map<String, dynamic>? data,
    T Function(Map<String, dynamic>) decode,
    String Function(T) owner,
  ) async {
    final plan = _plan(shop);
    if ((data != null && data['tenantId'] != shop) ||
        (data == null && originalId.isEmpty) ||
        originalId.contains('/')) {
      throw StateError('سجل غير صالح لهذا المتجر');
    }
    final id = originalId.isEmpty ? const Uuid().v4() : originalId;
    final body = data == null ? null : {...data, 'id': id};
    if (plan.usesPosLanMaster) {
      final lan = books(shop);
      if (body == null) {
        await lan.remove(table, id);
      } else {
        await lan.save(table, id, body);
      }
    } else if (plan.isPosCloudAllowed) {
      if (cloud?.authToken == null)
        throw StateError('أعد الاتصال لحفظ التعديلات');
      if (body == null) {
        await cloud!.deleteDocument('$table/$id');
      } else {
        await cloud!.setDocument(
          '$table/$id',
          body,
          isUpdate: originalId.isNotEmpty,
        );
      }
    } else {
      final box = LocalDbService.getBox<T>(table);
      // Earlier transfers stored staff under the bare ID. Keep that key only for its owner.
      final legacy = box.get(id);
      final key = legacy != null && owner(legacy) == shop ? id : '$shop/$id';
      final existing = box.get(key);
      if (existing != null && owner(existing) != shop) {
        throw StateError('السجل يعود لمتجر آخر');
      }
      if (body == null) {
        await box.delete(key);
      } else {
        await box.put(key, decode(body));
      }
    }
  }

  Future<void> saveStaff(StaffMemberModel staff) =>
      _staff(staff.tenantId, staff.id, staff.toJson());
  Future<void> deleteStaff(String tenantId, String id) =>
      _staff(tenantId, id, null);
  Future<void> _staff(String shop, String id, Map<String, dynamic>? body) =>
      _write<StaffMemberModel>(
        shop,
        'staff',
        id,
        body,
        StaffMemberModel.fromJson,
        (s) => s.tenantId,
      );

  Future<void> saveRole(String shop, PosRoleModel role) =>
      _role(shop, role.id, role.toJson());
  Future<void> deleteRole(String shop, String id) => _role(shop, id, null);
  Future<void> _role(String shop, String id, Map<String, dynamic>? body) =>
      _write<PosRoleModel>(
        shop,
        'roles',
        id,
        body,
        PosRoleModel.fromJson,
        (r) => r.tenantId,
      );
}

final roleListProvider = StreamProvider.autoDispose
    .family<List<PosRoleModel>, String>(
      (ref, id) => ref.watch(staffRepositoryProvider).watchRoles(id),
    );
final staffListProvider = StreamProvider.autoDispose
    .family<List<StaffMemberModel>, String>(
      (ref, id) => ref.watch(staffRepositoryProvider).watchStaff(id),
    );
