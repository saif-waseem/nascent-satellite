import 'package:gd_health/device_versions.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'device_vault.dart';

class TemporaryLicenseFailure implements Exception {
  final int status;
  final String? requestId;
  final DateTime occurredAt = DateTime.now().toUtc();
  TemporaryLicenseFailure(this.status,{this.requestId});
  @override
  String toString() =>
      'تعذّر تأكيد استجابة خدمة الترخيص ($status). تحقّق من الباقة المنشورة قبل إعادة المحاولة. '
      '${occurredAt.toIso8601String()}${requestId==null?'':' • $requestId'}';
}

class SeatDenied implements Exception {
  final String message;
  final String? reason;
  SeatDenied(this.message, {this.reason});
  @override
  String toString() => message;
}

class DeviceSeat {
  static const _vault = DeviceVault();
  static String get realtimeEndpoint {
    final uri=Uri.parse(_service);
    return uri.replace(scheme:uri.scheme=='https'?'wss':'ws',path:'/realtime/v1').toString();
  }
  static String get realtimeKey => _publishable;

  static const _service = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://axcdhxubqzbzjpbhyvvf.supabase.co',
  );
  static const _publishable = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_wVnAoc2K3TewY6Wpb0-D4Q_fX94VBMH',
  );
  static final _keys = <String, Future<String>>{};
  static Future<String> _deviceKey(String module) async {
    final pending = _keys.putIfAbsent(module, () => _device(module));
    try {
      return await pending;
    } finally {
      if (identical(_keys[module], pending)) _keys.remove(module);
    }
  }

  static String displayLabel(String tenant, String module, String deviceHash) =>
      sha256.convert(utf8.encode('gd-label-v1|$tenant|$module|$deviceHash'))
          .toString().substring(0, 8).toUpperCase();

  static Future<String?> transferLabel(String tenant, String module) async {
    final key = await _vault.read(key: 'seat_key_$module');
    if (key == null || key.isEmpty) return null;
    return displayLabel(tenant, module, sha256.convert(utf8.encode(key)).toString());
  }

  static Future<String> _device(String module) async {
    final existing = await _vault.read(key: 'seat_key_$module');
    if (existing != null) return existing;
    final random = Random.secure();
    final key = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await _vault.write(key: 'seat_key_$module', value: key);
    return key;
  }

  static Future<Map<String, dynamic>> _call(
    Map<String, dynamic> data, {
    String? firebaseToken,
  }) async {
    // A seat is unique per tenant, module and device. Replay the same
    // request once if the response was lost after registration.
    final retry =
        data['action'] == 'seat' ||
        (firebaseToken != null &&
            (data['action'] == 'configure' ||
                ['status', 'begin'].contains(data['op'])));
    for (var attempt = 0; ; attempt++) {
      try {
        return await _send(data, firebaseToken);
      } catch (e) {
        final temporary =
            e is TimeoutException ||
            e is SocketException ||
            e is HttpException ||
            e is TemporaryLicenseFailure;
        if (!retry || !temporary || attempt >= 1) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    }
  }

  static Future<Map<String, dynamic>> _send(
    Map<String, dynamic> data,
    String? firebaseToken,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final endpoint = switch (data['action']) {
        'cars-sync' => 'cars-sync',
        'ledger-read' => 'ledger-read',
        'staff' => 'pos-staff',
        _ => 'device-license',
      };
      final request = await client.postUrl(Uri.parse('$_service/functions/v1/$endpoint'));
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set('apikey', _publishable);
      if (firebaseToken != null)
        request.headers.set('x-firebase-token', firebaseToken);
      request.write(jsonEncode(data));
      final reply = await request.close().timeout(const Duration(seconds: 15));
      if ([502, 503, 504].contains(reply.statusCode)) {
        final id=reply.headers['sb-request-id']?.firstOrNull;
        throw TemporaryLicenseFailure(reply.statusCode,
          requestId:id!=null && RegExp(r'^[a-fA-F0-9-]{16,64}$').hasMatch(id)?id:null);
      }
      if(data['action']=='staff' && reply.statusCode==404) {
        throw StateError('خدمة الموظفين والدوام غير متاحة على الخادم. راجع سوبر أدمن');
      }
      final result =
          jsonDecode(
                await utf8.decoder
                    .bind(reply)
                    .join()
                    .timeout(const Duration(seconds: 12)),
              )
              as Map<String, dynamic>;
      if (reply.statusCode != 200) {
        // The seat endpoint only returns enrollment decisions on 200/403.
        // Proxy and maintenance responses cannot revoke a local seat.
        if (data['action'] == 'seat' && reply.statusCode != 403) {
          throw StateError('تعذّر الاتصال بخدمة اعتماد الأجهزة (${reply.statusCode})');
        }
        switch (result['reason']) {
          case 'pending_transfer':
            throw StateError('هناك نقل باقة قيد التنفيذ. أكمل النقل أو ألغِه قبل تعديل الباقة أو عدد الأجهزة.');
          case 'transfer_required':
            throw StateError('توجد أجهزة مفعلة. استخدم نقل بيانات الاشتراك لتغيير الباقة.');
          case 'capacity':
            throw SeatDenied('اكتمل عدد الأجهزة المسموح بها في هذا الاشتراك', reason: 'capacity');
          case 'revoked':
            throw SeatDenied('ألغى السوبر أدمن تفعيل هذا الجهاز');
          case 'inactive':
            throw SeatDenied('الاشتراك غير منشور أو انتهت صلاحيته');
          case 'activation':
            throw SeatDenied('كود تفعيل الجهاز غير صحيح');
          default:
            throw StateError(
              'تعذر الاتصال بخدمة اعتماد الأجهزة (${reply.statusCode})',
            );
        }
      }
      return result;
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String,dynamic>> archive(String tenant,String resource,{String? after,String? code}) async {
    final cars=resource=='car_profile';
    if(!cars && resource!='customers' && resource!='sales_invoices')throw ArgumentError('Unknown collection');
    if (cars && code!=null){
      return _send({'action':'ledger-read','resource':resource,'code':code},null);
    }
    final module=cars?'cars':'pos';
    final key=await _vault.read(key:'seat_key_$module');
    if(tenant.trim().isEmpty || key==null || key.isEmpty)throw StateError('فعّل هذا الجهاز أولاً');
    return _send({'action':'ledger-read','resource':resource,'tenant':tenant,'device':key,if(after!=null)'after':after},null);
  }

  // Do not replay an approval code if the connection is lost.
  static Future<Map<String,dynamic>> staff(
    String tenant, Map<String,dynamic> payload, {String? ownerToken}
  ) async {
    if(tenant.trim().isEmpty || const ['issue','preflight'].contains(payload['op']) != (ownerToken != null)){
      throw StateError('تأكد من المتجر واعتماد المالك');
    }
    return _send({
      ...payload, 'tenant':tenant,'module':'pos','action':'staff',
      if(ownerToken==null)'device':await _deviceKey('pos'),
    }, ownerToken);
  }

  static Future<Map<String,dynamic>> carsSync(String tenant, Map<String,dynamic> payload) async {
    final key=await _vault.read(key:'seat_key_cars');
    if(tenant.trim().isEmpty || key==null || key.isEmpty) throw StateError('فعّل هذا الجهاز أولاً');
    return _send({...payload,'action':'cars-sync','tenant':tenant,'device':key},null);
  }

  static Future<List<Map<String,dynamic>>> staffRows(String tenant,String table) async {
    final result=await staff(tenant,{'op':'list','table':table});
    final rows=(result['rows'] as List).cast<Map<String,dynamic>>();
    if(rows.any((r)=>r['tenantId']!=tenant))throw StateError('سجل من متجر آخر');
    return rows;
  }

  static Future<Map<String, dynamic>> transfer(
    String tenant,
    String module,
    Map<String, dynamic> request, {
    String? ownerToken,
  }) async {
    final data = await _call({
      ...request,
      'tenant': tenant,
      'module': module,
      'action': ownerToken == null ? 'transfer' : 'manageTransfer',
      if (ownerToken == null) 'device': await _deviceKey(module),
    }, firebaseToken: ownerToken);
    if (data['error'] != null)
      throw StateError('تعذّر نقل الباقة (${data['error']})');
    return data;
  }

  static Future<void> configure({
    required String token,
    required String tenant,
    required String module,
    required String tier,
    required int capacity,
    required bool active,
    required String? code,
    required DateTime? expiry,
  }) async {
    final result=await _call({
      'action': 'configure',
      'tenant': tenant,
      'module': module,
      'tier': tier,
      'capacity': capacity,
      'active': active,
      'code': code,
      'expiry': expiry?.toUtc().toIso8601String(),
    }, firebaseToken: token);
    if(result['saved']!=true){throw StateError('لم يؤكّد الخادم حفظ الاشتراك. تحقّق من حالة المزامنة');}
  }

  // Validate both freshly received and stored responses. A malformed
  // value must never erase a valid license or turn into an unlimited one.
  static bool _validSeat(Map<String, dynamic> seat) {
    const tiers = {'A', 'B', 'C_MONTHLY', 'D'};
    final capacity = seat['capacity'];
    final expiry = seat['expiry'];
    final transfer = seat['transfer'];
    return seat['allowed'] == true &&
        tiers.contains(seat['tier']) &&
        seat.containsKey('expiry') &&
        (expiry == null ||
            (expiry is String && DateTime.tryParse(expiry) != null)) &&
        (capacity == null ||
            (capacity is int && (capacity == -1 || capacity > 0))) &&
        (transfer == null ||
            (transfer is Map<String, dynamic> &&
                transfer['pending'] == true &&
                transfer['id'] is String &&
                (transfer['id'] as String).isNotEmpty &&
                tiers.contains(transfer['source']) &&
                tiers.contains(transfer['target'])));
  }

  static Future<Map<String, dynamic>?> cached(
    String tenant,
    String module,
  ) async {
    final stored = await _vault.read(key: 'seat/$module/$tenant');
    if (stored == null) return null;
    try {
      final seat = jsonDecode(stored);
      return seat is Map<String, dynamic> && _validSeat(seat) ? seat : null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> check(String tenant, String module) async {
    try {
      // Checking an existing enrollment must never mint a replacement identity.
      final key = await _vault.read(key: 'seat_key_$module');
      if (key == null || key.isEmpty) {
        throw StateError('تعذّر قراءة هوية الجهاز المحفوظة.');
      }
      await _requestSeat(tenant, module, '', key);
    } on SeatDenied {
      try {
        await _vault.delete(key: 'seat/$module/$tenant');
      } catch (_) {
        // A vault fault must not mask the server denial in this session.
      }
      rethrow;
    }
  }

  static Future<void> reserve(String tenant, String module, String code) async {
    final device = await _deviceKey(module);
    await _requestSeat(tenant, module, code, device);
  }

  static Future<void> _requestSeat(
    String tenant, String module, String code, String device,
  ) async {
    final decision = await _call({
      'action': 'seat',
      'tenant': tenant,
      'module': module,
      'device': device,
      'code': code,
    });
    if (!_validSeat(decision))
      throw StateError('تعذّر التحقق من استجابة الترخيص');
    final prior = await cached(tenant,module);
    decision.remove('planNotice');
    if (prior != null && decision['transfer']==null) {
      if (prior['tier']!=decision['tier']) {
        decision['planNotice']={
          'id': DateTime.now().microsecondsSinceEpoch.toString(),
          'from':prior['tier'],'to':decision['tier'],
        };
      } else if(prior['planNotice'] is Map) {
        decision['planNotice']=prior['planNotice'];
      }
    }
    await _vault.write(
      key: 'seat/$module/$tenant',
      value: jsonEncode(decision),
    );
    VersionService.heartbeat(module,tenant,device:device);
  }
}
