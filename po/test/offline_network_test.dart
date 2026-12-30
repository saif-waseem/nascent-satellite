import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_app/core/error/app_error.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';

void main() {
  for (final connected in [true, false]) {
    test(
      'REST reads terminate with dead connection, interface = $connected',
      () async {
        var requests = 0;
        final service = FirestoreRestService(
          projectId: 'demo',
          apiKey: 'test',
          authToken: 'test',
          online: () => connected,
          readTimeout: const Duration(milliseconds: 30),
        );
        await http
            .runWithClient(
              () async {
                await expectLater(
                  service.getDocument('tenants/demo'),
                  throwsA(isA<NetworkError>()),
                );
                expect(await service.getCollection('products'), isEmpty);
                expect(await service.runQuery('shift_sessions', {}), isEmpty);
                expect(requests, connected ? 3 : 0);
              },
              () => MockClient((_) {
                requests++;
                return Completer<http.Response>().future;
              }),
            )
            .timeout(const Duration(seconds: 1));
      },
    );
  }
}
