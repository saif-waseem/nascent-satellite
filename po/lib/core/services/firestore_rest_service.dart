import '../providers/network_provider.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../providers/tenant_provider.dart' show tenantIdProvider;
import '../error/app_error.dart';

import 'firebase_rest_auth_service.dart';

final firestoreRestServiceProvider = Provider((ref) {
  ref.watch(tenantIdProvider); // Replace the session cache even if Firebase UID is unchanged.
  final token = ref.watch(authRestServiceProvider.select((auth) => auth.idToken));
  return FirestoreRestService(
    projectId: 'my-store-b0723',
    apiKey: 'AIzaSyCjmGWBANCyPt3sFF6L7Cxp1N1I_w_E5Ws',
    authToken: token,
    online: () => ref.mounted && ref.read(networkAvailableProvider),
  );
});

class OfflineRead implements Exception { const OfflineRead(); }

class FirestoreRestService {
  final String projectId;
  final String apiKey;
  final String? authToken;
  final String baseUrl;
  final bool Function()? online;
  final Duration readTimeout;

  Future<http.Response> _read(Future<http.Response> Function() request) {
    if (online?.call() == false) throw const OfflineRead();
    return request().timeout(readTimeout);
  }

  FirestoreRestService({
    required this.projectId,
    required this.apiKey,
    this.authToken,
    this.online,
    this.readTimeout = const Duration(seconds: 4),
  }) : baseUrl = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (authToken != null) 'Authorization': 'Bearer $authToken',
      };

  /// Activation must consult the issuing store even on the first launch.
  /// Unlike inventory queries it must never use cached search results.
  Future<List<Map<String,dynamic>>> lookupPosCode(String code) async{
    final uri=Uri.parse('$baseUrl:runQuery').replace(queryParameters:{'key':apiKey});
    final response=await http.post(uri,headers:_headers,body:jsonEncode({
      'structuredQuery':{'from':[{'collectionId':'tenants'}],'where':{'fieldFilter':{'field':{'fieldPath':'posActivationCode'},'op':'EQUAL','value':{'stringValue':code}}},'limit':2}
    })).timeout(const Duration(seconds:15));
    if(response.statusCode!=200)throw StateError('تعذّر الاتصال بخدمة الترخيص (${response.statusCode})');
    return [for(final row in jsonDecode(response.body) as List) if(row['document']!=null) _fromFirestore(row['document'])];
  }
  // --- Core CRUD Operations ---

  Future<Map<String, dynamic>?> getDocument(String path) async {
    final url = '$baseUrl/$path?key=$apiKey';
    final epoch = _epoch;
    try {
      if (authToken == null) return null;
      
      final response = await _read(() => http.get(Uri.parse(url), headers: _headers));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final result = _fromFirestore(data);
        _remember(url, result, epoch);
        return result;
      }
      _checkAccess(response.statusCode);
      if (response.statusCode == 404) {
        _cache.remove(url);
        return null;
      }
      if (response.statusCode < 500) throw ServerError();
      final cached = _recall(url) as Map<String, dynamic>?;
      if (cached != null) return cached;
      throw ServerError('فشل الحصول على البيانات من الخادم (Status: ${response.statusCode})');
    } catch (e) {
      if (e is AppError) rethrow;
      debugPrint('REST ERROR: getDocument($path) -> $e');
      final cached = _recall(url) as Map<String, dynamic>?;
      if (cached != null) return cached;
      throw NetworkError();
    }
  }

  Future<List<Map<String, dynamic>>> getCollection(String path, {String? queryParams}) async {
    final url = '$baseUrl/$path?key=$apiKey${queryParams != null ? '&$queryParams' : ''}';
    final epoch = _epoch;
    try {
      if (authToken == null) return [];

      final response = await _read(() => http.get(Uri.parse(url), headers: _headers));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final List documents = data['documents'] ?? [];
        final results = documents.map((doc) => _fromFirestore(doc)).toList();
        _remember(url, results, epoch);
        return results;
      }
      _checkAccess(response.statusCode);
      if (response.statusCode < 500) throw ServerError();
      return (_recall(url) as List? ?? []).cast<Map<String, dynamic>>();
    } catch (e) {
      if (e is AppError) rethrow;
      debugPrint('REST ERROR: getCollection($path) -> $e');
      return (_recall(url) as List? ?? []).cast<Map<String, dynamic>>();
    }
  }

  Future<void> setDocument(String path, Map<String, dynamic> data, {bool isUpdate = false}) async {
    final url = '$baseUrl/$path?key=$apiKey';
    final firestoreData = _toFirestore(data, path);
    
    if (authToken == null) throw NetworkError();

    try {
      String requestUrl = url;
      if (isUpdate) {
        final fields = (firestoreData['fields'] as Map<String, dynamic>).keys;
        if (fields.isNotEmpty) {
          // Correctly repeat updateMask.fieldPaths for each field
          final mask = fields.map((f) => 'updateMask.fieldPaths=$f').join('&');
          requestUrl += '&$mask';
        }
      }

      final response = isUpdate 
          ? await http.patch(Uri.parse(requestUrl), body: json.encode(firestoreData), headers: _headers).timeout(const Duration(seconds: 20))
          : await http.post(Uri.parse('$baseUrl/${path.substring(0,path.lastIndexOf('/'))}?key=$apiKey&documentId=${Uri.encodeQueryComponent(path.split('/').last)}'), body: json.encode(firestoreData), headers: _headers).timeout(const Duration(seconds: 20));

      _checkAccess(response.statusCode);
      if (response.statusCode != 200 && response.statusCode != 201) {
        debugPrint('REST ERROR: setDocument failed ${response.statusCode}: ${response.body}');
        throw ServerError('فشل حفظ البيانات (Status: ${response.statusCode})');
      } else {
        _cache.clear();
        _epoch++;
        final savedData = json.decode(response.body);
        final parsed = _fromFirestore(savedData);
        _remember(url, parsed, _epoch);
      }
    } catch (e) {
      debugPrint('REST ERROR: setDocument($path) -> $e');
      if (e is AppError) rethrow;
      throw NetworkError();
    }
  }

  Future<void> deleteDocument(String path) async {
    if (authToken == null) throw NetworkError();
    try {
      final response = await http.delete(Uri.parse('$baseUrl/$path?key=$apiKey'), headers: _headers).timeout(const Duration(seconds: 20));
      _checkAccess(response.statusCode);
      if (![200,204,404].contains(response.statusCode)) throw ServerError();
      _cache.clear();
      _epoch++;
    } on AppError {
      rethrow;
    } catch (_) {
      throw NetworkError();
    }
  }

  // --- Complex Queries ---

  Future<List<Map<String,dynamic>>> fetchTransferRows(String collection,String tenant) async {
    if(authToken==null)throw NetworkError();
    final parent=collection.contains('/')?'/${collection.substring(0,collection.lastIndexOf('/'))}':'';
    final url='$baseUrl$parent:runQuery?key=$apiKey';
    final response=await http.post(Uri.parse(url),headers:_headers,body:jsonEncode({'structuredQuery':{
      'from':[{'collectionId':collection.split('/').last}],
      'where':{'fieldFilter':{'field':{'fieldPath':'tenantId'},'op':'EQUAL','value':{'stringValue':tenant}}}
    }})).timeout(const Duration(seconds:60));
    _checkAccess(response.statusCode);
    if(response.statusCode!=200)throw StateError('تعذّر التأكد من سجلات $collection');
    return [for(final row in jsonDecode(utf8.decode(response.bodyBytes)) as List)
      if(row['document']!=null)_fromFirestore(row['document'])];
  }

  Future<List<Map<String, dynamic>>> runQuery(String collectionId, Map<String, dynamic> structuredQuery) async {
    final url = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents:runQuery?key=$apiKey';
    final body = {
      'structuredQuery': {
        'from': [{'collectionId': collectionId}],
        ...structuredQuery,
      }
    };
    final cacheKey = jsonEncode(body);

    final epoch = _epoch;
    try {
      if (authToken == null) return [];
      
      final response = await _read(() => http.post(Uri.parse(url), body: json.encode(body), headers: _headers));
      if (response.statusCode == 200) {
        final List data = json.decode(response.body);
        final results = data
            .where((item) => item['document'] != null)
            .map((item) => _fromFirestore(item['document']))
            .toList();
        
        _remember(cacheKey, results, epoch);
        return results;
      }
      _checkAccess(response.statusCode);
      if (response.statusCode < 500) throw ServerError();
      return (_recall(cacheKey) as List? ?? []).cast<Map<String, dynamic>>();
    } catch (e) {
      if (e is AppError) rethrow;
      debugPrint('REST ERROR: runQuery -> $e');
      return (_recall(cacheKey) as List? ?? []).cast<Map<String, dynamic>>();
    }
  }

  // Cloud fallback is short-lived and limited to this tenant and auth session.
  // Never read legacy cache_* preferences shared across users.
  final _cache = <String, (DateTime, String)>{};

  int _epoch = 0;

  void _checkAccess(int status) {
    if (status == 401 || status == 403) {
      _cache.clear();
      _epoch++;
      throw PermissionError();
    }
  }

  void _remember(String key, Object value, int epoch) {
    if (epoch != _epoch) return;
    if (_cache.length >= 64) _cache.remove(_cache.keys.first);
    _cache[key] = (DateTime.now().add(const Duration(minutes: 5)), jsonEncode(value));
  }

  dynamic _recall(String key) {
    final entry = _cache[key];
    if (entry == null || !entry.$1.isAfter(DateTime.now())) return null;
    return jsonDecode(entry.$2);
  }

  // --- Data Mapping Utilities ---

  Map<String, dynamic> _fromFirestore(Map<String, dynamic> doc) {
    final fields = doc['fields'] as Map<String, dynamic>? ?? {};
    final result = <String, dynamic>{};
    
    // Extract ID from full name path: projects/{project}/databases/(default)/documents/{path}/{id}
    final String name = doc['name'] ?? '';
    result['id'] = name.split('/').last;

    fields.forEach((key, value) {
      result[key] = _parseValue(value);
    });
    
    return result;
  }

  dynamic _parseValue(Map<String, dynamic> value) {
    if (value.containsKey('stringValue')) return value['stringValue'];
    if (value.containsKey('integerValue')) return int.tryParse(value['integerValue'].toString()) ?? 0;
    if (value.containsKey('doubleValue')) return (value['doubleValue'] as num?)?.toDouble() ?? 0.0;
    if (value.containsKey('booleanValue')) return value['booleanValue'];
    if (value.containsKey('timestampValue')) {
      try {
        return DateTime.parse(value['timestampValue']);
      } catch (_) {
        return DateTime.now();
      }
    }
    if (value.containsKey('mapValue')) {
      final mapFields = value['mapValue']['fields'] as Map<String, dynamic>? ?? {};
      return mapFields.map((k, v) => MapEntry(k, _parseValue(v)));
    }
    if (value.containsKey('arrayValue')) {
      final list = value['arrayValue']['values'] as List? ?? [];
      return list.map((v) => _parseValue(v)).toList();
    }
    if (value.containsKey('nullValue')) return null;
    return null;
  }

  Map<String, dynamic> _toFirestore(Map<String, dynamic> data, [String? path]) {
    final fields = <String, dynamic>{};
    data.forEach((key, value) {
      if (key == 'id') return;
      final mapped = _mapValue(value);
      if (mapped != null) {
        fields[key] = mapped;
      }
    });
    return {
      'fields': fields,
    };
  }

  Map<String, dynamic>? _mapValue(dynamic value) {
    if (value == null) return {'nullValue': null};
    if (value is String) return {'stringValue': value};
    if (value is int) return {'integerValue': value.toString()};
    if (value is double) return {'doubleValue': value};
    if (value is bool) return {'booleanValue': value};
    if (value is DateTime) return {'timestampValue': value.toUtc().toIso8601String()};
    // Hive decodes nested maps with dynamic keys after restarting the app.
    if (value is Map) {
      final fields = <String, dynamic>{};
      value.forEach((k, v) {
        if (k is! String) throw const FormatException('Invalid queued field name');
        final m = _mapValue(v);
        if (m != null) fields[k] = m;
      });
      return {'mapValue': {'fields': fields}};
    }
    if (value is List) {
      return {
        'arrayValue': {
          'values': value.map((v) => _mapValue(v)).where((v) => v != null).toList()
        }
      };
    }
    return null;
  }
}
