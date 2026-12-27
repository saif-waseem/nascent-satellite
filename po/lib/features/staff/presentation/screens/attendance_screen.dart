import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_models/shared_models.dart';
import '../../../../core/providers/tenant_provider.dart';
import '../../../settings/data/staff_repository.dart';
import '../../../common/presentation/widgets/staff_roles_tab.dart';
import '../../data/attendance_repository.dart';
import '../../../../core/providers/permissions_provider.dart';

class AttendanceScreen extends ConsumerWidget {
  const AttendanceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenantId = ref.watch(tenantIdProvider);
    final staffAsync = ref.watch(staffListProvider(tenantId));
    final currentStaff = ref.watch(currentStaffProvider);
    final isManagerial = currentStaff?.roleName.toLowerCase() == 'admin' || currentStaff?.roleName.toLowerCase() == 'manager';

    return Scaffold(
      appBar: AppBar(
        title: const Text('حضور وانصراف الموظفين'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (context) => const AttendanceHistoryScreen()),
            ),
          ),
        ],
      ),
      floatingActionButton: currentStaff!=null && (currentStaff.pinCode??'').isNotEmpty && ref.watch(permissionsProvider).contains(PosPermission.manageSettings) ? FloatingActionButton.extended(
        onPressed: () => showStaffEditor(context,tenantId),
        icon: const Icon(Icons.person_add),
        label: const Text('إضافة موظف'),
      ) : null,
      body: staffAsync.when(
        data: (staffList) {
          final visibleStaff = isManagerial 
            ? staffList 
            : staffList.where((s) => s.id == currentStaff?.id).toList();

          if (visibleStaff.isEmpty) {
            return const Center(child: Text('لا يوجد موظفون متاحون'));
          }

          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: visibleStaff.length,
            itemBuilder: (context, index) {
              final staff = visibleStaff[index];
              return _StaffAttendanceCard(staff: staff);
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, __) => Center(child: Text('Error: $e')),
      ),
    );
  }

}

class _StaffAttendanceCard extends ConsumerWidget {
  final StaffMemberModel staff;
  const _StaffAttendanceCard({required this.staff});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenantId = ref.watch(tenantIdProvider);
    final activeAttendanceAsync = ref.watch(activeAttendanceProvider((tenantId: tenantId, staffId: staff.id)));

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        title: Text(staff.name, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(staff.roleName),
        leading: IconButton(
          icon: const Icon(Icons.history, color: Colors.blue),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => AttendanceHistoryScreen(staffId: staff.id, staffName: staff.name),
            ),
          ),
        ),
        trailing: activeAttendanceAsync.when(
          data: (active) => _buildActionButton(context, ref, active, tenantId),
          loading: () => const CircularProgressIndicator(),
          error: (_, __) => const Icon(Icons.error, color: Colors.red),
        ),
      ),
    );
  }

  Widget _buildActionButton(BuildContext context, WidgetRef ref, AttendanceModel? active, String tenantId) {
    if (active == null) {
      return ElevatedButton.icon(
        onPressed: () => _handleCheckIn(context, ref, tenantId),
        icon: const Icon(Icons.login),
        label: const Text('تسجيل حضور'),
        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
      );
    } else {
      return ElevatedButton.icon(
        onPressed: () => _handleCheckOut(context, ref, active, tenantId),
        icon: const Icon(Icons.logout),
        label: const Text('تسجيل انصراف'),
        style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.white),
      );
    }
  }

  Future<void> _handleCheckIn(BuildContext context, WidgetRef ref, String tenantId) async {
    final pin = await _showPinDialog(context);
    if (!context.mounted || pin == null || ref.read(tenantIdProvider) != tenantId) return;
    if (pin != (staff.pinCode ?? '')) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('كود PIN خاطئ'), backgroundColor: Colors.red));
      }
      return;
    }

    await ref.read(attendanceRepositoryProvider).checkIn(AttendanceModel(
      id: '',
      staffId: staff.id,
      staffName: staff.name,
      tenantId: tenantId,
      checkIn: DateTime.now(),
    ));

    if (!context.mounted) return;
    ref.invalidate(activeAttendanceProvider((tenantId: tenantId, staffId: staff.id)));
  }

  Future<void> _handleCheckOut(BuildContext context, WidgetRef ref, AttendanceModel active, String tenantId) async {
    final pin = await _showPinDialog(context);
    if (!context.mounted || pin == null || ref.read(tenantIdProvider) != tenantId) return;
    if (pin != (staff.pinCode ?? '')) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('كود PIN خاطئ'), backgroundColor: Colors.red));
      }
      return;
    }

    await ref.read(attendanceRepositoryProvider).checkOut(tenantId, active.id, DateTime.now());
    if (!context.mounted) return;
    ref.invalidate(activeAttendanceProvider((tenantId: tenantId, staffId: staff.id)));
  }

  Future<String?> _showPinDialog(BuildContext context) async {
    // Null always cancels. Only explicit confirmation can return an empty string.
    if ((staff.pinCode ?? '').isEmpty) {
      return showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('تأكيد التسجيل للموظف ${staff.name}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(dialog, ''), child: const Text('تأكيد')),
          ],
        ),
      );
    }
    // Try Biometric first if on mobile
    try {
      final auth = LocalAuthentication();
      final canAuthenticateWithBiometrics = await auth.canCheckBiometrics;
      final canAuthenticate = canAuthenticateWithBiometrics || await auth.isDeviceSupported();

      if (canAuthenticate) {
        final didAuthenticate = await auth.authenticate(
          localizedReason: 'يرجى المصادقة لتسجيل الحضور/الانصراف',
          options: const AuthenticationOptions(stickyAuth: true),
        );
        if (didAuthenticate) return staff.pinCode; // Success, bypass PIN
      }
    } catch (e) {
      debugPrint('Biometric auth error: $e');
    }

    if (!context.mounted) return null;
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('تأكيد الهوية: ${staff.name}'),
        content: TextField(
          controller: controller,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'كود PIN'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('تأكيد')),
        ],
      ),
    );
  }
}

class AttendanceHistoryScreen extends ConsumerWidget {
  final String? staffId;
  final String? staffName;
  const AttendanceHistoryScreen({super.key, this.staffId, this.staffName});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenantId = ref.watch(tenantIdProvider);
    final historyAsync = ref.watch(attendanceHistoryProvider((tenantId: tenantId, staffId: staffId)));

    return Scaffold(
      appBar: AppBar(
        title: Text(staffName != null ? 'سجل حضور: $staffName' : 'سجل الحضور العام'),
      ),
      body: historyAsync.when(
        data: (history) => ListView.builder(
          itemCount: history.length,
          itemBuilder: (context, index) {
            final record = history[index];
            final checkInDate = record.checkIn.toString().substring(0, 10);
            final checkInTime = record.checkIn.toString().substring(11, 16);
            final checkOutTime = record.checkOut != null ? record.checkOut.toString().substring(11, 16) : '--:--';

            return Card(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: ListTile(
                title: Text(record.staffName, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('التاريخ: $checkInDate | الحضور: $checkInTime | الانصراف: $checkOutTime'),
                leading: const Icon(Icons.event_note, color: Colors.blue),
              ),
            );
          },
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, __) => Center(child: Text('خطأ: $e')),
      ),
    );
  }
}
