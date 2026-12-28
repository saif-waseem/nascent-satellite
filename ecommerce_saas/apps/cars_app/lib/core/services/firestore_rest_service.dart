import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../error/app_error.dart';

import 'firebase_rest_auth_service.dart';

final firestoreRestServiceProvider = Provider((ref) {
  final authState = ref.watch(authRestServiceProvider);
  return FirestoreRestService(
    projectId: 'my-store-b0723',
    apiKey: 'AIzaSyCjmGWBANCyPt3sFF6L7Cxp1N1I_w_E5Ws',
    authToken: authState.idToken,
  );
});

class FirestoreRestService {
  final String projectId;
  final String apiKey;
  final String? authToken;
  final String baseUrl;

  FirestoreRestService({
    required this.projectId,
    required this.apiKey,
    this.authToken,
  }) : baseUrl = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (authToken != null) 'Authorization': 'Bearer $authToken',
      };

  // Never cache license queries or fall back to cached search results.
  Future<Map<String,dynamic>?> carsLicense({String? code,String? id, http.Client? client}) async {
    if ((code==null)==(id==null) || code=='' || id=='') throw ArgumentError('Expected one license selector');
    final c=client??http.Client();
    try {
      final uri=Uri.parse(id==null?'$baseUrl:runQuery':'$baseUrl/tenants/${Uri.encodeComponent(id)}').replace(queryParameters:{'key':apiKey});
      final response=await (id!=null?c.get(uri,headers:_headers):c.post(uri,headers:_headers,body:utf8.encode(jsonEncode({
          'structuredQuery':{'from':[{'collectionId':'tenants'}],'where':{'fieldFilter':{'field':{'fieldPath':'carsActivationCode'},'op':'EQUAL','value':{'stringValue':code}}},'limit':2}
        })))).timeout(const Duration(seconds:12));
      if(response.statusCode==404 && id!=null)return null;
      if(response.statusCode!=200) throw StateError('تعذّر التحقق من اشتراك السيارات (${response.statusCode})');
      final payload=jsonDecode(utf8.decode(response.bodyBytes));
      final docs=id!=null?[payload]:[for(final row in payload as List) if(row['document']!=null) row['document']];
      if(docs.isEmpty)return null;
      if(docs.length!=1)throw const FormatException('رمز مكرر، راجع السوبر أدمن');
      final doc=docs.single as Map<String,dynamic>;
      final key=(doc['name'] as String).split('/').last;
      final data=_fromFirestore(doc);
      if(key.isEmpty || (id!=null && key!=id) || (code!=null && data['carsActivationCode']!=code)) throw const FormatException('بيانات الاشتراك غير متطابقة');
      return {...data,'id':key};
    } finally {if(client==null)c.close();}
  }

  // Permission and tenant data must be authorized on each request. Local
  // contracts and offline licenses have their own storage and lifecycle.
  Future<http.Response> _authorized(Future<http.Response> Function() send) async {
    if (authToken == null || authToken!.isEmpty) throw PermissionError();
    final http.Response response;
    try {
      response = await send().timeout(const Duration(seconds: 15));
    } catch (_) {
      throw NetworkError();
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw PermissionError();
    }
    if (response.statusCode != 404 && response.statusCode ~/ 100 != 2) {
      throw ServerError();
    }
    return response;
  }

  Future<Map<String, dynamic>?> getDocument(String path) async {
    final uri = Uri.parse('$baseUrl/$path?key=$apiKey');
    final response = await _authorized(() => http.get(uri, headers: _headers));
    if (response.statusCode == 404) return null;
    return _fromFirestore(jsonDecode(utf8.decode(response.bodyBytes)));
  }

  Future<List<Map<String, dynamic>>> getCollection(String path, {String? queryParams}) async {
    final uri = Uri.parse('$baseUrl/$path?key=$apiKey${queryParams != null ? '&$queryParams' : ''}');
    final response = await _authorized(() => http.get(uri, headers: _headers));
    if (response.statusCode == 404) return [];
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    return [for (final doc in data['documents'] ?? []) _fromFirestore(doc)];
  }

  Future<void> setDocument(String path, Map<String, dynamic> data, {bool isUpdate = false}) async {
    final url = '$baseUrl/$path?key=$apiKey';
    final firestoreData = _toFirestore(data, path);
    
    final fields = (firestoreData['fields'] as Map<String, dynamic>).keys;
    final mask = fields.map((f) => '&updateMask.fieldPaths=${Uri.encodeQueryComponent(f)}').join();
    final collection = path.substring(0, path.lastIndexOf('/'));
    final id = Uri.encodeQueryComponent(path.split('/').last);
    final body = jsonEncode(firestoreData);
    final response = await _authorized(() => isUpdate
        ? http.patch(Uri.parse('$url$mask'), body: body, headers: _headers)
        : http.post(Uri.parse('$baseUrl/$collection?key=$apiKey&documentId=$id'), body: body, headers: _headers));
    if (response.statusCode == 404) throw ServerError();
  }

  Future<void> deleteDocument(String path) async {
    final uri = Uri.parse('$baseUrl/$path?key=$apiKey');
    await _authorized(() => http.delete(uri, headers: _headers));
  }

  Future<List<Map<String, dynamic>>> runQuery(String collectionId, Map<String, dynamic> structuredQuery) async {
    final uri = Uri.parse('$baseUrl:runQuery?key=$apiKey');
    final response = await _authorized(() => http.post(uri,headers:_headers,body:jsonEncode({
      'structuredQuery': {
        ...structuredQuery,
        'from': [{'collectionId': collectionId}],
      }
    })));
    if (response.statusCode == 404) return [];
    final rows = jsonDecode(utf8.decode(response.bodyBytes)) as List;
    return [for(final row in rows) if(row['document'] != null) _fromFirestore(row['document'])];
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
      if (key == 'id' || key == 'name') return; 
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
    if (value is Map<String, dynamic>) {
      final fields = <String, dynamic>{};
      value.forEach((k, v) {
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
