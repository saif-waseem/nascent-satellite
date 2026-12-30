import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/providers/permissions_provider.dart';
import '../../../../core/providers/tenant_provider.dart';
import '../../data/shift_repository.dart';

class ShiftRequirementTile extends HookConsumerWidget {
  const ShiftRequirementTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shop = ref.watch(tenantIdProvider);
    final saving = useState(false);
    if (shop.isEmpty || !ref.hasPermission(PosPermission.manageSettings)) {
      return const SizedBox.shrink();
    }
    final enabled = ref.watch(shiftRequiredProvider);
    return Card(
      margin: const EdgeInsets.only(bottom: 20),
      child: SwitchListTile(
        title: const Text('اشتراط فتح وردية قبل البيع'),
        subtitle: Text(
          enabled
              ? 'على هذا الجهاز، يفتح الموظف وردية ويغلقها قبل تبديل الموظف. يُحفظ الخيار تلقائياً لهذا المتجر.'
              : 'البيع مباشر على هذا الجهاز. إن كانت هناك وردية مفتوحة تستمر حتى إغلاقها. لا يتغير الحضور والانصراف.',
        ),
        value: enabled,
        onChanged: saving.value
            ? null
            : (value) async {
                saving.value = true;
                try {
                  final prefs = ref.read(sharedPreferencesProvider);
                  if (!await prefs.setBool(shiftRequirementKey(shop), value)) {
                    await prefs.reload();
                    throw StateError('save failed');
                  }
                  if (context.mounted) ref.invalidate(shiftRequiredProvider);
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('تعذّر حفظ إعداد الوردية. أعد المحاولة.'),
                      ),
                    );
                  }
                } finally {
                  if (context.mounted) saving.value = false;
                }
              },
      ),
    );
  }
}
