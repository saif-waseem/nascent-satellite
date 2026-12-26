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
  static Future<void> watch(String tenant, [String? buyer]) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final scope = tenant.isEmpty ? '' : field(tenant, buyer);
    if (_bound == scope) return;
    _bound = scope;
    try {
      await _bridge.invokeMethod(tenant.isEmpty ? 'clear' : 'watch', {
        'tenant': tenant,
        'buyer': buyer ?? '',
        'field': scope,
      });
    } catch (_) {
      if (_bound == scope) _bound = null;
    }
  }
}
