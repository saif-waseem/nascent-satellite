import 'dart:convert';
import 'package:cars_app/core/error/app_error.dart';
import 'package:cars_app/core/services/firestore_rest_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final status in [401, 403]) {
    test(
      'private REST calls reject $status without replaying old data',
      () async {
        const path = 'tenants/one';
        const key =
            'cache_https://firestore.googleapis.com/v1/projects/demo/databases/(default)/documents/tenants/one?key=test';
        SharedPreferences.setMockInitialValues({
          key: jsonEncode({'name': 'old'}),
        });
        final client = FirestoreRestService(
          projectId: 'demo',
          apiKey: 'test',
          authToken: 'session',
        );
        await http.runWithClient(() async {
          final denied = throwsA(isA<PermissionError>());
          await expectLater(client.getDocument(path), denied);
          await expectLater(client.getCollection('tenants'), denied);
          await expectLater(client.runQuery('roles', {}), denied);
          await expectLater(
            client.setDocument(path, {'name': 'changed'}, isUpdate: true),
            denied,
          );
          await expectLater(client.deleteDocument(path), denied);
          expect(
            (await SharedPreferences.getInstance()).getString(key),
            jsonEncode({'name': 'old'}),
          );
        }, () => MockClient((_) async => http.Response('{}', status)));
      },
    );
  }
  test('only the current server value is used', () async {
    final client = FirestoreRestService(
      projectId: 'demo',
      apiKey: 'test',
      authToken: 'session',
    );
    var status = 200;
    await http.runWithClient(
      () async {
        expect((await client.getDocument('tenants/one'))?['name'], 'current');
        status = 503;
        await expectLater(
          client.getDocument('tenants/one'),
          throwsA(isA<ServerError>()),
        );
      },
      () => MockClient(
        (_) async => http.Response(
          jsonEncode({
            'name': 'tenants/one',
            'fields': {
              'name': {'stringValue': 'current'},
            },
          }),
          status,
        ),
      ),
    );
  });
}
