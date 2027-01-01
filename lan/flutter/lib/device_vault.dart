import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The Windows plugin reads and replaces a single file for all keys. Keep
/// staff snapshots, device checks and LAN updates from racing in this isolate.
class DeviceVault {
  const DeviceVault();
  static const _storage = FlutterSecureStorage();
  static Future<void>? _tail;

  static Future<void> drain() async {
    await _tail?.timeout(const Duration(seconds: 5), onTimeout: () {});
  }

  Future<T> _serial<T>(Future<T> Function() operation) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      if (previous != null) await previous;
      return await operation();
    } finally {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    }
  }

  Future<String?> read({required String key}) =>
      _serial(() => _storage.read(key: key));

  Future<void> write({required String key, required String value}) =>
      _serial(() async {
        if (await _storage.read(key: key) == value) return;
        await _storage.write(key: key, value: value);
        if (await _storage.read(key: key) != value) {
          throw const FormatException(
            'تعذّر تأكيد الحفظ الآمن على الجهاز. تحقق من المساحة والصلاحيات.',
          );
        }
      });

  Future<void> delete({required String key}) =>
      _serial(() => _storage.delete(key: key));
}
