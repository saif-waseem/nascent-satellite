import 'package:shared_models/shared_models.dart';
import '../models/sync_queue_item.dart';
import 'local_db_service.dart';
import 'media_service.dart';

// Run inside the existing durable queue, including on Windows. No product scan or old snapshot write.
class MediaSync {
  final MediaService service;
  final _uploads = <String, String>{};
  MediaSync(this.service);

  Future<void> prepare(SyncQueueItem item, String shop) async {
    if (item.data['tenantId'] != shop ||
        LocalDbService.storesOnlyLocally(shop)) {
      throw StateError('لا يمكن رفع الصور لهذا المتجر');
    }
    final data = item.data;
    final catalog = item.collectionPath.startsWith('catalog/');
    final documents = <Map>[
      if (!catalog) data,
      if (catalog)
        for (final key in ['patch', 'backup', 'before'])
          if (data[key] is Map) data[key] as Map,
    ];
    final replacements = <String, String>{};
    for (final doc in documents) {
      final images = doc['images'];
      if (images is! List) continue;
      for (final path in images.whereType<String>()) {
        if (path.isEmpty || MediaService.remote(path)) continue;
        final url = _uploads[path] ??= await service.upload(
          path,
          shop,
          'products',
        );
        replacements[path] = url;
      }
    }
    if (replacements.isEmpty) return;
    if (LocalDbService.storesOnlyLocally(shop))
      throw StateError('تغيّرت الباقة');
    List<String> resolve(List images) =>
        images.cast<String>().map((s) => replacements[s] ?? s).toList();
    for (final doc in documents) {
      if (doc['images'] is List) doc['images'] = resolve(doc['images']);
    }
    final box = LocalDbService.getBox<ProductModel>('products');
    final latest = box.get(item.id);
    if (latest != null &&
        latest.tenantId == shop &&
        latest.images.any(replacements.containsKey)) {
      // Keep edits performed during the upload. Never recreate a deleted row.
      await box.put(item.id, latest.copyWith(images: resolve(latest.images)));
    }
    await item.save();
  }
}
