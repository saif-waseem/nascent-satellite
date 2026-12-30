import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'local_db_service.dart';
import 'media_service.dart';

class StorageService {
  final MediaService media;
  StorageService(this.media);

  Future<String?> pickAndUploadImage({
    required String tenantId,
    String folder = 'products',
  }) async {
    final image = await media.pickImage();
    if (image == null) return null;
    final local = await media.saveToLocal(image, tenantId);
    // Product photos travel with their durable catalog job after save.
    if (folder == 'products' || LocalDbService.storesOnlyLocally(tenantId))
      return local;
    return media.upload(local, tenantId, folder);
  }
}

final storageServiceProvider = Provider(
  (ref) => StorageService(ref.watch(mediaServiceProvider)),
);
