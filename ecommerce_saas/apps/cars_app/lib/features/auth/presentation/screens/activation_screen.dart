import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_models/shared_models.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/providers/tenant_provider.dart';
import '../../../../core/services/local_db_service.dart';
import '../../../../core/services/cars_supabase_service.dart';
import '../../../../core/theme/app_theme.dart';

class ActivationScreen extends HookConsumerWidget {
  const ActivationScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final codeController = useTextEditingController();
    final isLoading = useState(false);

    Future<void> activateWithTenant(TenantModel tenant) async {
      await LocalDbService.getBox<TenantModel>('tenants').put(tenant.id, tenant);
      if (!context.mounted) return;
      await ref.read(tenantIdProvider.notifier).setTenantId(tenant.id);
      if (context.mounted) ref.invalidate(tenantProvider);
    }

    Future<void> activate() async {
      final code = codeController.text.trim();
      if (code.isEmpty) return;

      isLoading.value = true;
      try {
        // 1. Try Supabase SQL Database first (New Architecture)
        final supabaseService = CarsSupabaseService();
        final supabaseTenant = await supabaseService.findTenantByActivationCode(code);

        if (supabaseTenant != null) {
          if (!supabaseTenant.hasActiveCarsSubscription || supabaseTenant.carsActivationCode != code) {
            throw const FormatException('اشتراك عقود السيارات غير فعّال أو انتهت صلاحيته');
          }
          await activateWithTenant(supabaseTenant);
          return;
        }

        // 2. Fallback: Firebase Firestore SDK
        try {
          final query = await FirebaseFirestore.instance
              .collection('tenants')
              .where('carsActivationCode', isEqualTo: code)
              .limit(1)
              .get();

          if (query.docs.isNotEmpty) {
            final doc = query.docs.first;
            final tenantData = {...doc.data().map((k,v)=>MapEntry(k,v is Timestamp?v.toDate():v)), 'id':doc.id};
            final tenant = TenantModel.fromJson(tenantData);

            if (tenant.hasActiveCarsSubscription && tenant.carsActivationCode == code) {
              await activateWithTenant(tenant);
              return;
            }
          }
        } catch (_) {}

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('كود التفعيل غير صحيح أو اشتراك المعرض غير فعّال'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('خطأ في الاتصال: $e'), backgroundColor: Colors.red),
          );
        }
      } finally {
        isLoading.value = false;
      }
    }


    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: AppColors.clay,
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 450),
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 15, offset: Offset(0, 5)),
                ],
                border: const Border(top: BorderSide(color: AppColors.gold, width: 4)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: AppColors.lapis.withOpacity(0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Center(child: Text('🚗', style: TextStyle(fontSize: 38))),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'برنامج عقود السيارات',
                    style: GoogleFonts.amiri(
                      fontSize: 26,
                      fontWeight: FontWeight.bold,
                      color: AppColors.lapis,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'القواعد السحابية الجديدة • نظام التيرات والإكسل',
                    style: GoogleFonts.cairo(fontSize: 13, color: Colors.black54),
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    controller: codeController,
                    style: GoogleFonts.cairo(fontSize: 15),
                    decoration: InputDecoration(
                      labelText: 'كود تفعيل عقود السيارات',
                      labelStyle: GoogleFonts.cairo(color: AppColors.lapis),
                      prefixIcon: const Icon(Icons.vpn_key, color: AppColors.gold),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppColors.gold, width: 2),
                      ),
                      filled: true,
                      fillColor: AppColors.clay.withOpacity(0.5),
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      onPressed: isLoading.value ? null : activate,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.lapis,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 2,
                      ),
                      child: isLoading.value
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                            )
                          : Text(
                              'تفعيل وتسجيل الدخول',
                              style: GoogleFonts.cairo(fontWeight: FontWeight.bold, fontSize: 15),
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text('الباقة A اشتراك مدفوع لحفظ العقود محلياً.'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
