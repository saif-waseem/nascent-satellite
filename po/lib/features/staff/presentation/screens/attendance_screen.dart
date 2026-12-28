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
    final isManagerial =
        currentStaff != null &&
        currentStaff.tenantId == tenantId &&
        ['admin', 'manager'].contains(currentStaff.roleName.toLowerCase()) &&
        ref.hasPermission(PosPermission.viewReports) &&
        ref.hasPermission(PosPermission.viewShifts);

    return Scaffold(
      appBar: AppBar(
        title: const Text('حضور وانصراف الموظفين'),
        actions: [
          if (isManagerial)
            IconButton(
              icon: const Icon(Icons.history),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => const AttendanceHistoryScreen(),
                ),
              ),
            ),
        ],
      ),
      floatingActionButton:
          currentStaff != null &&
              (currentStaff.pinCode ?? '').isNotEmpty &&
              ref
                  .watch(permissionsProvider)
                  .contains(PosPermission.manageSettings)
          ? FloatingActionButton.extended(
              onPressed: () => showStaffEditor(context, tenantId),
              icon: const Icon(Icons.person_add),
              label: const Text('إضافة موظف'),
            )
          : null,
      body: staffAsync.when(
        data: (staffList) {
          final visibleStaff = isManagerial
              ? staffList
              : staffList.where((s) => s.id == currentStaff?.id).toList();

          if (visibleStaff.isEmpty) {
            return const Center(child: Text('لا يوجد موظفون متاحون'));
          }

          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
            itemCount: visibleStaff.length,
            itemBuilder: (context, index) {
              final staff = visibleStaff[index];
              return _StaffAttendanceCard(staff: staff);
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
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
    final activeAttendanceAsync = ref.watch(
      activeAttendanceProvider((tenantId: tenantId, staffId: staff.id)),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        title: Text(
          staff.name,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(staff.roleName),
        leading: IconButton(
          icon: const Icon(Icons.history, color: Colors.blue),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => AttendanceHistoryScreen(
                staffId: staff.id,
                staffName: staff.name,
              ),
            ),
          ),
        ),
        trailing: activeAttendanceAsync.when(
          data: (active) => _buildActionButton(context, ref, active, tenantId),
          loading: () => const CircularProgressIndicator(),
          error: (_, _) => IconButton(
            tooltip: 'تعذرت قراءة الدوام. أعد المحاولة',
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(attendanceFeedProvider(tenantId)),
          ),
        ),
      ),
    );
  }

  Widget _buildActionButton(
    BuildContext context,
    WidgetRef ref,
    AttendanceModel? active,
    String tenantId,
  ) {
    if (active == null) {
      return ElevatedButton.icon(
        onPressed: () => _handleCheckIn(context, ref, tenantId),
        icon: const Icon(Icons.login),
        label: const Text('تسجيل حضور'),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.green,
          foregroundColor: Colors.white,
        ),
      );
    } else {
      return ElevatedButton.icon(
        onPressed: () => _handleCheckOut(context, ref, active, tenantId),
        icon: const Icon(Icons.logout),
        label: const Text('تسجيل انصراف'),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.orange,
          foregroundColor: Colors.white,
        ),
      );
    }
  }

  Future<void> _handleCheckIn(
    BuildContext context,
    WidgetRef ref,
    String tenantId,
  ) async {
    final pin = await _showPinDialog(context);
    if (!context.mounted ||
        pin == null ||
        ref.read(tenantIdProvider) != tenantId) {
      return;
    }
    if (pin != (staff.pinCode ?? '')) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('كود PIN خاطئ'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    try {
      await ref
          .read(attendanceRepositoryProvider)
          .checkIn(
            AttendanceModel(
              id: '',
              staffId: staff.id,
              staffName: staff.name,
              tenantId: tenantId,
              checkIn: DateTime.now(),
            ),
          );
    } catch (_) {
      if (!context.mounted) return;
      ref.invalidate(attendanceFeedProvider(tenantId));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تعذّر تأكيد الدوام. تحقق من الاتصال وراجع السجل قبل إعادة المحاولة.',
          ),
        ),
      );
    }
  }

  Future<void> _handleCheckOut(
    BuildContext context,
    WidgetRef ref,
    AttendanceModel active,
    String tenantId,
  ) async {
    final pin = await _showPinDialog(context);
    if (!context.mounted ||
        pin == null ||
        ref.read(tenantIdProvider) != tenantId) {
      return;
    }
    if (pin != (staff.pinCode ?? '')) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('كود PIN خاطئ'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    try {
      await ref
          .read(attendanceRepositoryProvider)
          .checkOut(tenantId, active.id, DateTime.now());
    } catch (_) {
      if (!context.mounted) return;
      ref.invalidate(attendanceFeedProvider(tenantId));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تعذّر تأكيد الدوام. تحقق من الاتصال وراجع السجل قبل إعادة المحاولة.',
          ),
        ),
      );
    }
  }

  Future<String?> _showPinDialog(BuildContext context) async {
    // Null always cancels. Only explicit confirmation can return an empty string.
    if ((staff.pinCode ?? '').isEmpty) {
      return showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('تأكيد التسجيل للموظف ${staff.name}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, ''),
              child: const Text('تأكيد'),
            ),
          ],
        ),
      );
    }
    // Try Biometric first if on mobile
    try {
      final auth = LocalAuthentication();
      final canAuthenticateWithBiometrics = await auth.canCheckBiometrics;
      final canAuthenticate =
          canAuthenticateWithBiometrics || await auth.isDeviceSupported();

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
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
  }
}

class AttendanceHistoryScreen extends ConsumerWidget {
  final String? staffId;
  final String? staffName;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  const AttendanceHistoryScreen({
    super.key,
    this.staffId,
    this.staffName,
    this.periodStart,
    this.periodEnd,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenantId = ref.watch(tenantIdProvider);
    final employee = ref.watch(currentStaffProvider);
    final report = periodStart != null && periodEnd != null;
    final canReport =
        ref.hasPermission(PosPermission.viewReports) &&
        ref.hasPermission(PosPermission.viewShifts);
    if (employee == null ||
        employee.tenantId != tenantId ||
        ((report || employee.id != staffId) && !canReport)) {
      return const Scaffold(
        body: Center(child: Text('لا تملك صلاحية عرض هذا السجل')),
      );
    }
    final historyAsync = ref.watch(
      attendanceHistoryProvider((tenantId: tenantId, staffId: staffId)),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(
          staffName != null
              ? 'سجل حضور: $staffName'
              : report
              ? 'تقرير الحضور والانصراف'
              : 'سجل الحضور العام',
        ),
      ),
      body: Column(
        children: [
          if (historyAsync.hasValue &&
              ref.watch(attendanceRepositoryProvider).needsReview)
            ListTile(
              leading: const Icon(Icons.warning_amber),
              title: const Text(
                'توجد عمليات دوام قديمة لم تُطابق بعد. المعروض هو السجل المؤكد فقط.',
              ),
              trailing: IconButton(
                tooltip: 'إعادة المطابقة',
                icon: const Icon(Icons.refresh),
                onPressed: () =>
                    ref.invalidate(attendanceFeedProvider(tenantId)),
              ),
            ),
          Expanded(
            child: historyAsync.when(
              data: (history) {
                final records = report
                    ? history.where((r) {
                        final day = DateUtils.dateOnly(r.checkIn.toLocal());
                        return !day.isBefore(
                              DateUtils.dateOnly(periodStart!),
                            ) &&
                            !day.isAfter(DateUtils.dateOnly(periodEnd!));
                      }).toList()
                    : history;
                final open = records.where((r) => r.checkOut == null).length;
                final duration = records.fold(
                  Duration.zero,
                  (d, r) => r.checkOut == null
                      ? d
                      : d + r.checkOut!.difference(r.checkIn),
                );
                String date(DateTime time) =>
                    time.toLocal().toString().substring(0, 10);
                return ListView.builder(
                  itemCount: records.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (report)
                              Text(
                                'حسب تاريخ الحضور من ${date(periodStart!)} إلى ${date(periodEnd!)}',
                              ),
                            if (records.isEmpty)
                              const Text('لا توجد سجلات دوام لهذه الفترة')
                            else ...[
                              Text(
                                'سجلات الحضور ${records.length} • المفتوحة $open',
                              ),
                              Text(
                                'الدوام المكتمل ${duration.inHours} ساعة و${duration.inMinutes.remainder(60)} دقيقة',
                              ),
                            ],
                          ],
                        ),
                      );
                    }
                    final record = records[index - 1];
                    final checkInDate = record.checkIn
                        .toLocal()
                        .toString()
                        .substring(0, 10);
                    final checkInTime = record.checkIn
                        .toLocal()
                        .toString()
                        .substring(11, 16);
                    final checkOutTime = record.checkOut != null
                        ? record.checkOut!.toLocal().toString().substring(
                            date(record.checkOut!) == checkInDate ? 11 : 0,
                            16,
                          )
                        : 'لم يُسجّل بعد';

                    return Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: ListTile(
                        title: Text(
                          record.staffName,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'التاريخ: $checkInDate | الحضور: $checkInTime | الانصراف: $checkOutTime',
                        ),
                        leading: const Icon(
                          Icons.event_note,
                          color: Colors.blue,
                        ),
                      ),
                    );
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(
                child: TextButton(
                  onPressed: () =>
                      ref.invalidate(attendanceFeedProvider(tenantId)),
                  child: const Text('تعذرت قراءة سجل الدوام. أعد المحاولة'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
