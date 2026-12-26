import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:store_admin/features/shared/providers.dart';

class LicenseCheckWrapper extends ConsumerWidget {
  final Widget child;
  const LicenseCheckWrapper({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(currentTenantAuthProvider);
    if (authState.status == TenantAuthStatus.unauthenticated || authState.tenantId.isEmpty) {
      return child;
    }

    final tenantAsync = ref.watch(tenantProvider);

    return tenantAsync.when(
      data: (tenant) {
        if (tenant == null) {
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 56),
                    const SizedBox(height: 16),
                    const Text('عذراً، لم يتم العثور على بيانات المتجر', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 24),
                    ElevatedButton(
                      onPressed: () => ref.invalidate(tenantProvider),
                      child: const Text('إعادة المحاولة'),
                    ),
                    const SizedBox(height: 12),
                    TextButton.icon(
                      onPressed: () => ref.read(currentTenantAuthProvider.notifier).clearTenant(),
                      icon: const Icon(Icons.arrow_back, color: Colors.red),
                      label: const Text('العودة لصفحة التفعيل', style: TextStyle(color: Colors.red)),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        if (!tenant.isActive) {
          return Scaffold(body: Center(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('عطّل السوبر أدمن هذا المتجر'),
              TextButton(
                onPressed: () => ref.read(currentTenantAuthProvider.notifier).clearTenant(),
                child: const Text('تغيير المتجر'),
              ),
            ],
          )));
        }
        return child;
      },
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (err, stack) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline, color: Colors.red, size: 56),
                const SizedBox(height: 16),
                Text('فشل التحقق من الترخيص: $err', textAlign: TextAlign.center),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () => ref.invalidate(tenantProvider),
                  child: const Text('إعادة المحاولة'),
                ),
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: () => ref.read(currentTenantAuthProvider.notifier).clearTenant(),
                  icon: const Icon(Icons.arrow_back, color: Colors.red),
                  label: const Text('العودة لصفحة التفعيل', style: TextStyle(color: Colors.red)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
