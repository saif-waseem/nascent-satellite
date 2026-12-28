import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pos_app/core/error/app_error.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';
import 'package:pos_app/features/debts/data/debt_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const record = {
    'name': 'projects/demo/databases/(default)/documents/customers/one',
    'fields': {
      'tenantId': {'stringValue': 'a'},
    },
  };
  FirestoreRestService service([String? token = 'session']) =>
      FirestoreRestService(projectId: 'demo', apiKey: 'test', authToken: token);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final code in [401, 403]) {
    for (final kind in ['document', 'collection', 'query', 'write', 'delete']) {
      test('$kind rejects $code and never restores cached results', () async {
        var status = 200;
        final client = service();
        Future<dynamic> read() => switch (kind) {
          'collection' => client.getCollection('customers'),
          'query' => client.runQuery('customers', {}),
          _ => client.getDocument('customers/one'),
        };
        await http.runWithClient(
          () async {
            expect(await read(), isNotNull);
            status = code;
            final denied = switch (kind) {
              'write' => client.setDocument('customers/one', {
                'name': 'bad',
              }, isUpdate: true),
              'delete' => client.deleteDocument('customers/one'),
              _ => read(),
            };
            await expectLater(denied, throwsA(isA<PermissionError>()));
            status = 503;
            if (kind == 'collection' || kind == 'query') {
              expect(await read(), isEmpty);
            } else {
              await expectLater(read(), throwsA(isA<AppError>()));
            }
          },
          () => MockClient(
            (_) async => http.Response(
              jsonEncode(switch (kind) {
                'collection' => {
                  'documents': [record],
                },
                'query' => [
                  {'document': record},
                ],
                _ => record,
              }),
              status,
            ),
          ),
        );
      });
    }
  }
  test('temporary outage reuses only the same authenticated session', () async {
    var status = 200;
    final client = service();
    await http.runWithClient(
      () async {
        await client.getDocument('customers/one');
        status = 503;
        expect((await client.getDocument('customers/one'))?['tenantId'], 'a');
        for (final separate in [service('other'), service()]) {
          await expectLater(
            separate.getDocument('customers/one'),
            throwsA(isA<AppError>()),
          );
        }
        expect(await service(null).getDocument('customers/one'), isNull);
        expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      },
      () => MockClient((_) async => http.Response(jsonEncode(record), status)),
    );
  });

  test('nested debt history always sends the store filter', () async {
    final repo = DebtRepository(service());
    final paths = <String>[];
    await http.runWithClient(
      () async {
        await repo.getCustomerTransactions('one', tenantId: 'a');
        await repo.getSupplierTransactions('two', tenantId: 'a');
        await repo.getCustomerTransactions('user_three', tenantId: 'a');
      },
      () => MockClient((req) async {
        final q = jsonDecode(req.body)['structuredQuery'];
        expect(q['from'].single['collectionId'], 'transactions');
        expect(q['where']['fieldFilter'], {
          'field': {'fieldPath': 'tenantId'},
          'op': 'EQUAL',
          'value': {'stringValue': 'a'},
        });
        paths.add(req.url.path.split('/documents/').last);
        return http.Response('[]', 200);
      }),
    );
    expect(paths, [
      'customers/one:runQuery',
      'suppliers/two:runQuery',
      'users/three:runQuery',
    ]);
  });
}
