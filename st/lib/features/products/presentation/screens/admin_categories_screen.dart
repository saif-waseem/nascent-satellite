import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:store_admin/features/shared/widgets/admin_drawer.dart';
import 'package:store_admin/features/shared/providers.dart';
import 'package:store_admin/features/shared/icon_selector_dialog.dart';
import 'package:store_admin/core/localization/app_settings_controller.dart';
import 'package:store_admin/core/localization/resources/app_strings.dart';

class AdminCategoriesScreen extends HookConsumerWidget {
  const AdminCategoriesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncCategories = ref.watch(adminCategoriesProvider);
    final lang = ref.watch(appSettingsProvider).locale.languageCode;

    return Scaffold(
      drawer: const AdminDrawer(),
      appBar: AppBar(
        title: Text(AppStrings.get('categories', lang)),
      ),
      body: asyncCategories.when(
        data: (categories) => ListView.builder(
          itemCount: categories.length,
          itemBuilder: (context, index) {
            final cat = categories[index];
            return ListTile(
              leading: CircleAvatar(
                backgroundColor: Colors.blue.withOpacity(0.1),
                child: Icon(
                  IconData(int.tryParse(cat.icon) ?? 0xe163, fontFamily: 'MaterialIcons'),
                  color: Colors.blue,
                ),
              ),
              title: Text(cat.name),
              onTap: () => _showAddCategoryDialog(context,ref,lang,category:cat),
              trailing: Row(mainAxisSize:MainAxisSize.min,children:[
                IconButton(icon:const Icon(Icons.edit_outlined),tooltip:'تعديل التصنيف',
                  onPressed:()=>_showAddCategoryDialog(context,ref,lang,category:cat)),
                IconButton(
                icon: const Icon(Icons.delete_outline, color: Colors.red),
                onPressed: () => _confirmDelete(context, ref, cat),
              )]),
            );
          },
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showAddCategoryDialog(context, ref, lang),
        child: const Icon(Icons.add),
      ),
    );
  }

  void _showAddCategoryDialog(BuildContext context, WidgetRef ref, String lang, {CategoryModel? category}) {
    showDialog(
      context: context,
      builder: (ctx) => _AddCategoryDialog(category: category),
    );
  }

  void _confirmDelete(BuildContext context, WidgetRef ref, CategoryModel category) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Category?'),
        content: Text('Are you sure you want to delete "${category.name}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final tenantId = ref.read(currentTenantIdProvider);
              try {
                await CategoryCatalog.remove(tenantId,category.id);
                await ref.read(adminFirestoreServiceProvider).deleteCategory(category.id, tenantId);
                ref.invalidate(adminCategoriesProvider);
                if (ctx.mounted) Navigator.pop(ctx);
              } catch(e) {
                if(ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content:Text('تعذر حذف التصنيف: $e')));
              }
            },
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}

class _AddCategoryDialog extends HookConsumerWidget {
  final CategoryModel? category;
  const _AddCategoryDialog({this.category});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nameController = useTextEditingController(text:category?.name);
    final iconCode = useState(category?.icon ?? '0xe163'); // Default category icon

    final id=useMemoized(()=>category?.id ?? DateTime.now().microsecondsSinceEpoch.toString());
    return AlertDialog(
      title: Text(category==null?'إضافة تصنيف':'تعديل التصنيف'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: nameController,
            decoration: const InputDecoration(labelText: 'Category Name', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.grey[200], borderRadius: BorderRadius.circular(8)),
                child: Icon(IconData(int.tryParse(iconCode.value) ?? 0xe163, fontFamily: 'MaterialIcons')),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: FilledButton.tonal(
                  onPressed: () async {
                    final code = await showDialog<String>(context: context, builder: (ctx) => const IconSelectorDialog());
                    if (code != null) iconCode.value = code;
                  },
                  child: const Text('Select Icon'),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            if (nameController.text.isNotEmpty) {
              final tenantId = ref.read(currentTenantIdProvider);
              final updated=CategoryModel(id:id,name:nameController.text.trim(),icon:iconCode.value);
              try {
                await CategoryCatalog.save(tenantId,updated);
                await ref.read(adminFirestoreServiceProvider).updateCategory(updated,tenantId);
                ref.invalidate(adminCategoriesProvider);
                if(context.mounted) Navigator.pop(context);
              } catch(e) {
                if(context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('تعذر حفظ التصنيف: $e')));
              }
            }
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
