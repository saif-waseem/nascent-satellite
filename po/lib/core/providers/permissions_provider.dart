import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'tenant_provider.dart';
import '../../features/settings/data/staff_repository.dart';

class CurrentStaff extends Notifier<StaffMemberModel?> {
  @override
  StaffMemberModel? build() {
    // A staff session belongs to exactly one active store.
    ref.watch(tenantIdProvider);
    return null;
  }

  void set(StaffMemberModel? staff) {
    final tenant = ref.read(tenantIdProvider);
    if (staff != null && (tenant.isEmpty || staff.tenantId != tenant || !staff.isActive)) {
      return;
    }
    state = staff;
  }
}

final currentStaffProvider = NotifierProvider<CurrentStaff, StaffMemberModel?>(CurrentStaff.new);

enum PosPermission {
  viewSales,
  manageSales,
  viewProductStock,
  manageProducts,
  viewExpenses,
  manageExpenses,
  viewDebts,
  manageDebts,
  viewSuppliers,
  manageSuppliers,
  viewSettings,
  manageSettings,
  viewReports,
  manageOnlineOrders,
  viewAuditLogs,
  viewShifts,
  viewCustomers,
}

final permissionsProvider = Provider<Set<PosPermission>>((ref) {
  final staff = ref.watch(currentStaffProvider);
  
  if (staff == null) return const <PosPermission>{};

  // 1. Try to find the role in custom roles
  final rolesAsync = ref.watch(roleListProvider(staff.tenantId));
  final customRoles = rolesAsync.asData?.value;
  if (customRoles == null) return const <PosPermission>{};
  
  final customRole = customRoles.where((r) => r.name.toLowerCase() == staff.roleName.toLowerCase()).firstOrNull;
  if (customRole != null) {
    if (customRole.permissions.contains('manageSettings') && !canManageStaff(staff,customRoles)) {
      return const <PosPermission>{};
    }
    return PosPermission.values.where((p) => customRole.permissions.contains(p.name)).toSet();
  }

  // 2. Fallback to hardcoded defaults (admin, manager, cashier)
  switch (staff.roleName.toLowerCase()) {
    case 'admin':
      return canManageStaff(staff,customRoles) ? PosPermission.values.toSet() : const <PosPermission>{};
    case 'manager':
      return {
        PosPermission.viewSales,
        PosPermission.manageSales,
        PosPermission.viewProductStock,
        PosPermission.manageProducts,
        PosPermission.viewExpenses,
        PosPermission.manageExpenses,
        PosPermission.viewDebts,
        PosPermission.manageDebts,
        PosPermission.viewSuppliers,
        PosPermission.manageSuppliers,
        PosPermission.viewReports,
        PosPermission.viewAuditLogs,
        PosPermission.viewShifts,
        PosPermission.viewCustomers,
      };
    case 'cashier':
      return {
        PosPermission.viewSales,
        PosPermission.manageSales,
        PosPermission.viewProductStock,
        PosPermission.viewSuppliers,
        PosPermission.viewShifts,
        PosPermission.viewCustomers,
      };
    default:
      return const <PosPermission>{};
  }
});

extension PermissionX on WidgetRef {
  bool hasPermission(PosPermission permission) {
    final perms = watch(permissionsProvider);
    return perms.contains(permission);
  }
}
