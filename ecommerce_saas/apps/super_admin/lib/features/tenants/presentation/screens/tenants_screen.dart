import 'versions_screen.dart';
import 'health_bell.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../widgets/customer_build_stub.dart'
    if (dart.library.io) '../widgets/customer_build_io.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter/services.dart'; // For Clipboard
import 'package:super_admin/core/localization/resources/app_strings.dart';
import 'package:super_admin/features/shared/providers.dart';
import 'package:shared_models/shared_models.dart';
import 'package:super_admin/features/tenants/presentation/widgets/add_tenant_dialog.dart';
import 'package:super_admin/features/tenants/presentation/widgets/subscription_dialog.dart';
import 'package:super_admin/features/tenants/presentation/widgets/edit_tenant_dialog.dart';
import 'package:super_admin/features/shared/widgets/super_admin_drawer.dart';
import 'package:intl/intl.dart';

class TenantsScreen extends HookConsumerWidget {
  const TenantsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // For now mocking lang.value as 'ar' or 'en' based on system or simple toggle
    final lang = useState('ar');
    final tenants = ref.watch(filteredTenantsProvider);

    useEffect(() {
      Future.microtask(() => ref.read(superAdminFirestoreServiceProvider).refreshSubscriberCounts());
      return null;
    }, []);

    return Scaffold(
      drawer: const SuperAdminDrawer(),
      appBar: AppBar(
        title: Text(AppStrings.get('tenants', lang.value)),
        actions: [
          IconButton(tooltip:'تحديثات الأجهزة', icon:const Icon(Icons.system_update_alt),
            onPressed:()=>Navigator.of(context).push(MaterialPageRoute(builder:(_)=>VersionsScreen(
              shops:{for(final shop in ref.read(allTenantsProvider).value??<TenantModel>[])shop.id:shop.name},
            )),),
          ),
          const HealthBell(),
          IconButton(
            icon: const Icon(Icons.language),
            onPressed: () => lang.value = lang.value == 'ar' ? 'en' : 'ar',
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.read(superAdminFirestoreServiceProvider).refreshSubscriberCounts(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              onChanged: (v) => ref.read(tenantSearchQueryProvider.notifier).state = v,
              decoration: InputDecoration(
                hintText: AppStrings.get('search_tenants', lang.value),
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: tenants.isEmpty 
              ? Center(child: Text(AppStrings.get('no_tenants_found', lang.value)))
              : ListView.builder(
                  padding: EdgeInsets.only(bottom:88+MediaQuery.paddingOf(context).bottom),
                  itemCount: tenants.length,
                  itemBuilder: (context, index) {
                    final tenant = tenants[index];
                    return _TenantCard(tenant: tenant, lang: lang.value);
                  },
                ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async{
          final item=await showDialog<TenantModel>(context:context,builder:(_)=>AddTenantDialog(lang:lang.value));
          if(item!=null&&context.mounted)await showDialog<void>(context:context,builder:(_)=>SubscriptionDialog(tenant:item,lang:lang.value));
        },
        child: const Icon(Icons.add),
      ),
    );
  }
}

class _TenantCard extends ConsumerWidget {
  final TenantModel tenant;
  final String lang;
  
  const _TenantCard({required this.tenant, required this.lang});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool isExpired = tenant.expiryDate != null && tenant.expiryDate!.isBefore(DateTime.now());
    final bool isActive = tenant.isActive && !isExpired;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: isActive ? Colors.green.shade100 : Colors.red.shade100,
          child: Icon(
            isActive ? Icons.check_circle : Icons.warning,
            color: isActive ? Colors.green : Colors.red,
          ),
        ),
        title: Text(tenant.name, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            Icon(Icons.shop, size: 14, color: tenant.isStoreEnabled ? Colors.green : Colors.grey),
            Icon(Icons.point_of_sale, size: 14, color: tenant.isPosEnabled ? Colors.green : Colors.grey),
            Text('ID: ${tenant.id}'),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: _getTierColor(tenant.effectivePosTier).withOpacity(0.15),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _getTierColor(tenant.effectivePosTier), width: 0.8),
              ),
              child: Text(
                'Tier ${tenant.effectivePosTier == 'C_MONTHLY' ? 'C' : tenant.effectivePosTier}',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: _getTierColor(tenant.effectivePosTier),
                ),
              ),
            ),
            if (tenant.isTrialActive)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.teal.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.teal, width: 0.8),
                ),
                child: const Text(
                  'تجربة مجانية',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.teal),
                ),
              ),
          ],
        ),
        trailing: Text('${AppStrings.get('subscriber_count', lang)}: ${tenant.subscriberCount}'),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildInfoRow(context, lang == 'ar' ? 'كود الكاشير' : 'Cashier code',
                    tenant.posActivationCode ?? '-', isActivationCode: true),
                _buildInfoRow(context, lang == 'ar' ? 'انتهاء الكاشير' : 'Cashier expiry',
                    tenant.posExpiryDate != null ? DateFormat('yyyy/MM/dd').format(tenant.posExpiryDate!) :
                        (tenant.isPosEnabled ? (lang == 'ar' ? 'تاريخ غير مسجّل' : 'Date missing') : '-')),
                const Divider(),
                _buildInfoRow(context, lang == 'ar' ? 'كود المتجر' : 'Store code',
                    tenant.activationCode ?? '-', isActivationCode: true),
                _buildInfoRow(context, lang == 'ar' ? 'انتهاء المتجر' : 'Store expiry',
                    tenant.expiryDate != null ? DateFormat('yyyy/MM/dd').format(tenant.expiryDate!) : '-'),
                const SizedBox(height: 8),
                if (tenant.isCarsEnabled || (tenant.carsActivationCode != null && tenant.carsActivationCode!.isNotEmpty)) ...[
                  _buildInfoRow(context, 'انتهاء السيارات', 
                    tenant.carsExpiryDate != null ? '${DateFormat('yyyy/MM/dd').format(tenant.carsExpiryDate!)} (${_getRemainingDays(tenant.carsExpiryDate!)})' : 'تاريخ الانتهاء غير مسجّل'),
                  _buildInfoRow(context, 'كود السيارات', tenant.carsActivationCode ?? '-', isActivationCode: true),
                  const SizedBox(height: 8),
                ],
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    if (tenant.isStoreEnabled && isActive)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.android),
                        label: Text(lang == 'ar' ? 'إصدار تطبيق المتجر' : 'Build store app'),
                        onPressed: () async {
                          final windows = !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text(lang == 'ar' ? 'إصدار تطبيق أندرويد' : 'Build Android app'),
                              content: Text([
                                tenant.name,
                                'ID: ${tenant.id}',
                                if (windows)
                                  lang == 'ar' ? 'ستختار أيقونة المتجر ومفتاح توقيع النسخة على هذا الجهاز.' : 'Choose the launcher icon and signing key on this computer.'
                                else
                                  lang == 'ar' ? 'انسخ بيانات الإصدار إلى حاسوب التطوير، ثم شغّل Build-CustomerStore.ps1 من مجلد scripts.' : 'Copy the profile to the development PC clipboard, then run scripts/Build-CustomerStore.ps1.',
                              ].join('\n')),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx), child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel)),
                                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(windows ? (lang == 'ar' ? 'بدء الإصدار' : 'Start build') : (lang == 'ar' ? 'نسخ بيانات الإصدار' : 'Copy profile'))),
                              ],
                            ),
                          );
                          if (confirmed != true || !context.mounted) return;
                          final profile = jsonEncode({'tenantId': tenant.id, 'name': tenant.name});
                          try {
                            if (windows) {
                              await startCustomerBuild(profile);
                            } else {
                              await Clipboard.setData(ClipboardData(text: profile));
                              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lang == 'ar' ? 'تم نسخ بيانات الإصدار' : 'Build profile copied')));
                            }
                          } catch (error) {
                            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
                          }
                        },
                      ),
                    FilledButton.icon(
                      onPressed: () => showDialog(
                        context: context,
                        builder: (ctx) => SubscriptionDialog(tenant: tenant, lang: lang),
                      ),
                      icon: const Icon(Icons.history, size: 18),
                      label: Text(AppStrings.get('manage_subscription', lang)),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showDialog(
                        context: context,
                        builder: (ctx) => EditTenantDialog(tenant: tenant, lang: lang),
                      ),
                      icon: const Icon(Icons.edit, size: 18),
                      label: Text(lang == 'ar' ? 'تعديل' : 'Edit'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _toggleStatus(context, ref),
                      icon: Icon(tenant.isActive ? Icons.block : Icons.check_circle_outline, size: 18),
                      label: Text(tenant.isActive 
                        ? AppStrings.get('deactivate', lang) 
                        : AppStrings.get('activate', lang)
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tenant.isActive ? Colors.red : Colors.green,
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _confirmDelete(context, ref),
                      icon: const Icon(Icons.delete, size: 18),
                      label: Text(AppStrings.get('delete', lang)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Colors.red),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Color _getTierColor(String tier) {
    switch (tier) {
      case 'A':
        return Colors.blueGrey;
      case 'B':
        return Colors.blue;
      case 'C_MONTHLY':
        return Colors.indigo;
      case 'D':
        return Colors.purple;
      default:
        return Colors.grey;
    }
  }

  String _getRemainingDays(DateTime expiryDate) {
    final now = DateTime.now();
    final difference = expiryDate.difference(now).inDays;
    if (difference < 0) return 'منتهي';
    if (difference == 0) return 'ينتهي اليوم';
    return 'باقي $difference يوم';
  }

  Widget _buildInfoRow(BuildContext context, String label, String value, {bool isActivationCode = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text('$label:', style: const TextStyle(color: Colors.grey)),
          const SizedBox(width: 8),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                 Flexible(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w500), softWrap: true)),
                 if (isActivationCode && value != '-' && value != 'N/A')
                   IconButton(
                     icon: const Icon(Icons.copy, size: 16, color: Colors.blue),
                     onPressed: () {
                        Clipboard.setData(ClipboardData(text: value));
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم نسخ الكود')));
                     },
                     constraints: const BoxConstraints(minWidth:44,minHeight:44),
                     padding: const EdgeInsets.only(left: 8),
                   )
              ],
            )
          ),
        ],
      ),
    );
  }

  void _toggleStatus(BuildContext context, WidgetRef ref) {
    Future<void> toggle(bool active)async{try{await ref.read(superAdminFirestoreServiceProvider).setTenantActiveStatus(tenant.id,active);}catch(e){if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}} if (tenant.isActive) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(AppStrings.get('confirm_deactivate', lang)),
          content: Text(AppStrings.get('confirm_deactivate_msg', lang)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(AppStrings.get('cancel', lang))),
            TextButton(
              onPressed: () {
                toggle(false);
                Navigator.pop(ctx);
              },
              child: Text(AppStrings.get('deactivate', lang), style: const TextStyle(color: Colors.red)),
            ),
          ],
        ),
      );
    } else {
      toggle(true);
    }
  }

  void _confirmDelete(BuildContext context, WidgetRef ref) {
     showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(AppStrings.get('confirm_delete', lang)),
          content: Text(AppStrings.get('confirm_delete_msg', lang)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx), 
              child: Text(AppStrings.get('cancel', lang))
            ),
            TextButton(
              onPressed: () async {
                try{await ref.read(superAdminFirestoreServiceProvider).deleteTenant(tenant.id);}catch(e){if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content:Text(e.toString())));return;}if(!ctx.mounted)return;
                Navigator.pop(ctx);
              },
              child: Text(
                AppStrings.get('delete', lang), 
                style: const TextStyle(color: Colors.red)
              ),
            ),
          ],
        ),
      );
  }
}
