import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_models/shared_models.dart';
import 'package:uuid/uuid.dart';
import 'local_db_service.dart';

final mediaServiceProvider = Provider((ref) => MediaService());

class MediaService {
  static const _max = 6 * 1024 * 1024;
  Future<XFile?> pickImage() => ImagePicker().pickImage(
    source: ImageSource.gallery,
    maxWidth: 1024,
    maxHeight: 1024,
    imageQuality: 85,
  );

  Future<Directory> _store(String shop) async {
    if (shop.trim().isEmpty ||
        ['.', '..'].contains(shop) ||
        shop.contains(RegExp(r'[/\\:]'))) {
      throw StateError('معرّف المتجر غير صالح');
    }
    final docs = await getApplicationDocumentsDirectory();
    return Directory(p.join(docs.path, 'tenants', shop, 'media'));
  }

  Future<String> saveToLocal(XFile image, String shop) async {
    final dir = await _store(shop);
    await dir.create(recursive: true);
    final ext = p.extension(image.name).toLowerCase();
    final path = p.join(
      dir.path,
      const Uuid().v4() +
          (RegExp(r'^\.[a-z0-9]{1,6}$').hasMatch(ext) ? ext : '.jpg'),
    );
    await image.saveTo(path);
    return path;
  }

  static bool remote(String s) {
    final uri = Uri.tryParse(s);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  Future<String> upload(String path, String tenant, String kind) async {
    if (LocalDbService.storesOnlyLocally(tenant))
      throw StateError('الرفع غير متاح لهذه الباقة');
    final dir = await _store(tenant);
    final file = File(path);
    // Never read arbitrary paths from imported rows, a backup or a different shop.
    if (!p.equals(p.dirname(p.normalize(path)), dir.path) ||
        !RegExp(r'^[a-f0-9-]{36}\.[a-z0-9]{1,6}$').hasMatch(p.basename(path)) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file ||
        !p.equals(
          p.dirname(await file.resolveSymbolicLinks()),
          await dir.resolveSymbolicLinks(),
        )) {
      throw StateError('أعد اختيار الصورة من جهاز هذا المتجر');
    }
    if (await file.length() > _max)
      throw StateError('حجم الصورة يتجاوز 6 ميغابايت');
    final device = await const FlutterSecureStorage().read(key: 'seat_key_pos');
    if (device == null || device.isEmpty)
      throw StateError('اعتماد الجهاز غير متاح');
    final bytes = await file.readAsBytes();
    if (LocalDbService.storesOnlyLocally(tenant))
      throw StateError('تغيّرت الباقة');
    final endpoint = Uri.parse(
      '${ProductCatalog.url}/functions/v1/pos-media',
    ).replace(queryParameters: {'tenant': tenant, 'kind': kind});
    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers.addAll({
        'apikey': ProductCatalog.key,
        'x-pos-device': device,
        'Content-Type': 'application/octet-stream',
      })
      ..bodyBytes = bytes;
    final client = http.Client();
    try {
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 35));
      if (response.statusCode != 200)
        throw StateError('تعذر رفع الصورة (${response.statusCode})');
      final url = jsonDecode(response.body)['url'];
      if (url is! String ||
          !url.startsWith(
            '${ProductCatalog.url}/storage/v1/object/public/product-media/pos-v1/',
          ) ||
          !url.contains('/$kind/'))
        throw StateError('تعذر تأكيد رابط الصورة');
      return url;
    } finally {
      client.close();
    }
  }
}
