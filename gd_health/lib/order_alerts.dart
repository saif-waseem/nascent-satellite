import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class OrderAlerts {
  static const _bridge = MethodChannel('gd/orders');
  static String field(String tenant, [String? buyer]) {
    if (tenant.trim().isEmpty || buyer != null && buyer.isEmpty)
      throw ArgumentError('Missing recipient');
    final audience = buyer == null ? 'a' : 'b';
    final key = jsonEncode([tenant, buyer]);
    return 'gd$audience${sha256.convert(utf8.encode(key))}';
  }

  static String? _bound;
  static int _generation = 0;
  static Future<void> watch(
    String tenant, [
    String? buyer,
    bool renew = false,
  ]) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final scope = tenant.isEmpty ? '' : field(tenant, buyer);
    if (!renew && _bound == scope && scope.isNotEmpty) return;
    final attempt = ++_generation;
    _bound = null;
    try {
      final accepted = await _bridge.invokeMethod<bool>(
        tenant.isEmpty ? 'clear' : 'watch',
        {'tenant': tenant, 'buyer': buyer ?? '', 'field': scope},
      );
      if (attempt == _generation && accepted == true && scope.isNotEmpty)
        _bound = scope;
    } catch (_) {
      // Leave the scope unbound for a retry after auth or app resume.
    }
  }
}
