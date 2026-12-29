import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';

void main() {
  test(
    'queued variant maps with dynamic keys keep nested storage and quantities',
    () async {
      final rest = FirestoreRestService(
        projectId: 'demo',
        apiKey: 'demo',
        authToken: 'fixture',
      );
      final queued = <String, dynamic>{
        'tenantId': 'shop',
        'variants': [
          <dynamic, dynamic>{
            'stock': 7,
            'storageLocations': [
              <dynamic, dynamic>{'quantity': 7, 'name': 'Main'},
            ],
          },
        ],
      };
      late Map sent;
      await http.runWithClient(
        () => rest.setDocument('products/p', queued, isUpdate: true),
        () => MockClient((request) async {
          sent = jsonDecode(request.body);
          return http.Response(
            jsonEncode({...sent, 'name': 'products/p'}),
            200,
          );
        }),
      );
      final v = sent['fields']['variants']['arrayValue']['values'] as List;
      expect(v, hasLength(1));
      final fields = v.single['mapValue']['fields'];
      expect(fields['stock']['integerValue'], '7');
      expect(
        fields['storageLocations']['arrayValue']['values']
            .single['mapValue']['fields']['quantity']['integerValue'],
        '7',
      );
    },
  );
}
