import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../core/providers/network_provider.dart';
import 'package:gd_lan/local_books.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:uuid/uuid.dart';
import '../../../core/providers/tenant_provider.dart';
import 'package:gd_lan/device_seat.dart';
import 'package:gd_lan/master_setup.dart';
import '../../../core/providers/permissions_provider.dart';
import '../../../core/services/local_db_service.dart';

typedef StaffCall =
    Future<Map<String, dynamic>> Function(
      String shop,
      Map<String, dynamic> request,
    );

bool canManageStaff(StaffMemberModel s, List<PosRoleModel> roles) {
  if (!s.isActive || (s.pinCode ?? '').isEmpty) return false;
  final name = s.roleName.toLowerCase();
  final role = roles
      .where((r) => r.tenantId == s.tenantId && r.name.toLowerCase() == name)
      .firstOrNull;
  return role == null
      ? name == 'admin'
      : role.permissions.contains('manageSettings');
}

// Stream reads must not depend on the write guard that checks those same streams.
final staffReaderProvider = Provider<StaffRepository>((ref) {
  final tenant = ref.watch(tenantProvider).asData?.value;
  final online =
      tenant?.isPosCloudAllowed != true || ref.watch(networkAvailableProvider);
  return StaffRepository(tenant, online: online);
});

final Provider<StaffRepository> staffRepositoryProvider =
    Provider<StaffRepository>((ref) {
      final tenant = ref.watch(tenantProvider).asData?.value;
      return StaffRepository(
        tenant,
        authorizedActor: () {
          if (tenant == null || ref.read(tenantIdProvider) != tenant.id)
            return null;
          final active = ref.read(currentStaffProvider);
          final staff = ref.read(staffListProvider(tenant.id)).asData?.value;
          final roles = ref.read(roleListProvider(tenant.id)).asData?.value;
          return active != null &&
                  staff != null &&
                  staff.contains(active) &&
                  roles != null &&
                  canManageStaff(active, roles)
              ? active
              : null;
        },
      );
    });

class StaffRepository {
  final TenantModel? tenant;
  final StaffCall call;
  final bool online;
  static const _vault = FlutterSecureStorage();
  static final _versions = <String, int>{};

  Future<String?> _snapshotKey(String shop, String table) async {
    try {
      final label = await DeviceSeat.transferLabel(shop, 'pos');
      if (label != null) {
        return 'pos_d_${base64Url.encode(utf8.encode(shop))}_${label}_$table';
      }
    } catch (_) {
      // An unavailable secure store must not prevent an authorized online read.
    }
    return null;
  }

  Future<void> _forget(String shop, String table) async {
    final key = await _snapshotKey(shop, table);
    if (key == null) return;
    _versions[key] = (_versions[key] ?? 0) + 1;
    await _vault.delete(key: key);
  }

  Future<List<T>> _cloudRows<T>(
    String shop,
    String table,
    T Function(Map<String, dynamic>) decode,
  ) async {
    final key = await _snapshotKey(shop, table);
    final version = _versions[key] ?? 0;
    List<Map<String, dynamic>> scoped(Object? rows) => (rows as List)
        .cast<Map<String, dynamic>>()
        .where((row) => row['tenantId'] == shop)
        .toList();
    Map<String, dynamic> result;
    try {
      if (!online) throw const SocketException('offline');
      result = await call(shop, {
        'op': 'list',
        'table': table,
      }).timeout(const Duration(seconds: 4));
    } catch (error) {
      if (error is! SocketException &&
          error is! TimeoutException &&
          error is! TemporaryLicenseFailure) {
        await _forget(shop, table);
        rethrow;
      }
      final saved = key == null ? null : await _vault.read(key: key);
      if (saved == null) rethrow;
      return scoped(jsonDecode(saved)).map(decode).toList();
    }
    final docs = scoped(result['rows']);
    final rows = docs.map(decode).toList();
    if (key != null && version == (_versions[key] ?? 0)) {
      try {
        await _vault.write(key: key, value: jsonEncode(docs));
      } catch (_) {
        await _forget(shop, table);
      }
    }
    return rows;
  }

  final StaffMemberModel? Function()? authorizedActor;
  final LocalBooks Function(String) books;

  StaffRepository(
    this.tenant, {
    this.call = DeviceSeat.staff,
    this.online = true,
    this.authorizedActor,
    this.books = LocalBooks.new,
  });

  Future<void> setupManager(
    String shop,
    String code,
    String name,
    String pin,
  ) async {
    final plan = _plan(shop);
    if (!RegExp(r'^[A-F0-9]{20}$').hasMatch(code) ||
        name.trim().isEmpty ||
        name.length > 120 ||
        !RegExp(r'^[0-9]{4,6}$').hasMatch(pin)) {
      throw StateError('أدخل رمز الاعتماد والاسم ورمز دخول من 4 إلى 6 أرقام');
    }
    if (plan.usesPosLanMaster && !masterConfigured(shop)) {
      throw StateError('أكمل الإعداد على الحاسبة الرئيسية');
    }
    if (plan.usesPosLanMaster) await books(shop).checkPrimary();
    final roles = await watchRoles(shop).first;
    if ((await watchStaff(shop).first).any((s) => canManageStaff(s, roles))) {
      throw StateError('يوجد مدير بالفعل');
    }
    final approval = await call(shop, {
      'op': 'bootstrap',
      'tier': plan.effectivePosTier,
      'code': code,
      if (plan.isPosCloudAllowed) ...{'name': name.trim(), 'pin': pin},
    });
    final id = approval['id'];
    if (id is! String || !RegExp(r'^[a-f0-9-]{36}$').hasMatch(id))
      throw StateError('لم يصل اعتماد المدير');
    if (plan.isPosCloudAllowed) return;
    final manager = StaffMemberModel(
      id: id,
      tenantId: shop,
      name: name.trim(),
      roleName: 'admin',
      pinCode: pin,
      createdAt: DateTime.now(),
    );
    if (plan.usesPosLanMaster) {
      await books(shop).approveManager(manager.toJson());
    } else {
      final staff = LocalDbService.getBox<StaffMemberModel>('staff');
      if (staff.values.any(
        (s) => s.tenantId == shop && canManageStaff(s, roles),
      ))
        throw StateError('يوجد مدير بالفعل');
      await staff.put('$shop/$id', manager);
    }
  }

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
      yield await _cloudRows(id, table, decode);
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
    final actor = authorizedActor?.call();
    if (actor == null ||
        actor.tenantId != shop ||
        !actor.isActive ||
        (actor.pinCode ?? '').isEmpty) {
      throw StateError('يتطلب هذا التغيير مديراً معتمداً');
    }
    if (table == 'staff' &&
        originalId == actor.id &&
        (data == null ||
            data['isActive'] == false ||
            data['roleName'] != actor.roleName)) {
      throw StateError('لا يمكن إلغاء صلاحيات الحساب المستخدم');
    }
    if (table == 'roles' &&
        data != null &&
        const {
          'admin',
          'manager',
          'cashier',
        }.contains(data['name'].toString().trim().toLowerCase())) {
      throw StateError('هذا الاسم محجوز');
    }
    final id = originalId.isEmpty ? const Uuid().v4() : originalId;
    final body = data == null ? null : {...data, 'id': id};
    if (plan.usesPosLanMaster) {
      await books(
        shop,
      ).writePersonnel(table, id, body, actor.id, actor.pinCode!);
    } else if (plan.isPosCloudAllowed) {
      await _forget(shop, table);
      final confirmation = await call(shop, {
        'op': body == null ? 'delete' : 'save',
        'table': table,
        'id': id,
        'actor': actor.id,
        'pin': actor.pinCode,
        if (body != null) 'row': body,
      });
      if (confirmation['saved'] != true) throw StateError('تعذر تأكيد الحفظ');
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
      (ref, id) => ref.watch(staffReaderProvider).watchRoles(id),
      retry: (_, __) => null,
    );
final staffListProvider = StreamProvider.autoDispose
    .family<List<StaffMemberModel>, String>(
      (ref, id) => ref.watch(staffReaderProvider).watchStaff(id),
      retry: (_, __) => null,
    );
