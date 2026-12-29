import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_app/core/services/cashier_stock_service.dart';

class Device extends CashierStockService {
  final bool paired;
  Device(this.paired);
  @override
  Future<String?> deviceKey(String tenant) async => paired ? 'fixture' : null;
  @override
  Future<bool> linked(String tenant) async => paired;
}

class LostKey extends Device {
  LostKey() : super(true);
  @override
  Future<String?> deviceKey(String tenant) async => null;
}

void main() {
  const row = {
    'id': 'p',
    'tenant_id': 'demo',
    'name': 'one',
    'price': 12,
    'stock_quantity': 5,
    'updated_at': '2026-12-01T00:00:00Z',
  };
  const edit = {
    'tenantId': 'demo',
    'id': 'p',
    'operation': 'sample',
    'action': 'patch',
    'before': {'price': 12},
    'patch': {'price': 19},
    'backup': {
      'id': 'p',
      'tenantId': 'demo',
      'name': 'one',
      'price': 19,
      'stockQuantity': 4,
    },
  };
  Future<void> run(
    Map<String, dynamic> job,
    MockClientHandler handler, {
    bool paired = false,
  }) => http.runWithClient(
    () => Device(paired).writeProduct('p', job),
    () => MockClient(handler),
  );
  http.Response reply(Object obj) => http.Response(jsonEncode(obj), 200);
  test('missing paired key never downgrades to unpaired writes', () async {
    await expectLater(
      http.runWithClient(
        () => LostKey().writeProduct('p', edit),
        () => MockClient((r) async => fail('unexpected request')),
      ),
      throwsStateError,
    );
  });
  test(
    'linked RPC conflict stays pending and never falls back to REST',
    () async {
      final paths = <String>[];
      await expectLater(
        run(edit, (r) async {
          paths.add(r.url.path);
          return http.Response('{}', 409);
        }, paired: true),
        throwsStateError,
      );
      expect(paths, ['/rest/v1/rpc/write_cashier_catalog']);
    },
  );
  test(
    'unlinked edit checks existing row and only patches changed fields',
    () async {
      final methods = <String>[];
      final queued = Map<String, dynamic>.of(edit);
      await run(queued, (r) async {
        methods.add(r.method);
        expect(r.url.queryParameters['tenant_id'], 'eq.demo');
        expect(r.url.queryParameters['id'], 'eq.p');
        if (r.method == 'GET') return reply([row]);
        expect(r.method, 'PATCH');
        final body = jsonDecode(r.body) as Map;
        expect(body['price'], 19);
        expect(body.containsKey('stock_quantity'), isFalse);
        expect(r.url.queryParameters['updated_at'], 'eq.${row['updated_at']}');
        return reply([
          {...row, ...body},
        ]);
      });
      expect(methods, ['GET', 'PATCH']);
      expect(queued['backup']['stockQuantity'], 5);
    },
  );
  test(
    'concurrent edit or missing server ack cannot release pending operation',
    () async {
      for (final remote in [
        <Map>[],
        [
          {...row, 'price': 16},
        ],
        [row],
      ]) {
        await expectLater(
          run(edit, (r) async => reply(r.method == 'GET' ? remote : [])),
          throwsStateError,
        );
      }
    },
  );
  test(
    'a retry after a lost reply observes the committed change without writing again',
    () async {
      await run(Map.of(edit), (r) async {
        expect(r.method, 'GET');
        return reply([
          {...row, 'price': 19},
        ]);
      });
    },
  );
  test(
    'create conflict is only a successful retry for the same acknowledged record',
    () async {
      final job = {
        ...edit,
        'action': 'create',
        'before': {},
        'patch': {'price': 19, 'expiry_date': '2027-02-10T00:00:00.000'},
      };
      await run(
        job,
        (r) async => r.method == 'POST'
            ? http.Response('{}', 409)
            : reply([
                {
                  ...row,
                  'price': 19,
                  'expiry_date': '2027-02-10T00:00:00+00:00',
                },
              ]),
      );
      await expectLater(
        run(
          job,
          (r) async => r.method == 'POST'
              ? http.Response('{}', 409)
              : reply([
                  {...row, 'price': 25},
                ]),
        ),
        throwsStateError,
      );
    },
  );
  test('cannot write a snapshot belonging to another shop', () async {
    await expectLater(
      run(
        {
          ...edit,
          'backup': {'id': 'p', 'tenantId': 'foreign'},
        },
        (r) async {
          fail('unexpected request');
        },
      ),
      throwsStateError,
    );
  });
  test(
    'new offline product keeps its variants after Hive map deserialization',
    () async {
      final variants = [
        <dynamic, dynamic>{'size': 'S', 'color': 'red', 'stock': 4},
      ];
      final create = {
        ...edit,
        'action': 'create',
        'before': {},
        'patch': {'name': 'one', 'price': 19, 'variants': variants},
        'backup': {...(edit['backup'] as Map), 'variants': variants},
      };
      await run(create, (r) async {
        expect(r.method, 'POST');
        expect(r.headers['Prefer'], isNot(contains('merge-duplicates')));
        final body = jsonDecode(r.body) as Map;
        expect(body['variants'], variants);
        return reply([body]);
      });
    },
  );
}
