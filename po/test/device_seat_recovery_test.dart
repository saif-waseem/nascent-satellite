import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/device_seat.dart';

void main() {
  const endpoint = String.fromEnvironment('SUPABASE_URL');
  const fixture = 'http://127.0.0.1:38972';
  const seat = {
    'allowed': true,
    'tier': 'B',
    'capacity': 2,
    'expiry': '2099-01-01T00:00:00Z',
  };
  test(
    'damaged cache never opens a store or causes a startup exception',
    () async {
      for (final bad in [
        '{',
        '[]',
        jsonEncode({...seat, 'expiry': 'bad'}),
        jsonEncode({...seat, 'capacity': '2'}),
        jsonEncode({...seat, 'transfer': 'invalid'}),
        jsonEncode({
          ...seat,
          'transfer': {'pending': true},
        }),
        jsonEncode({'tier': 'A', 'allowed': true}),
      ]) {
        FlutterSecureStorage.setMockInitialValues({
          'seat/pos/shop': bad,
          'seat/cars/shop': jsonEncode(seat),
        });
        expect(await DeviceSeat.cached('shop', 'pos'), isNull);
        expect(await DeviceSeat.cached('shop', 'cars'), seat);
      }
    },
  );
  group('local device licensing', () {
    late HttpServer server;
    final requests = <Map<String, dynamic>>[];
    final replies = <(int, Object)>[];
    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      requests.clear();
      replies.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 38972);
      server.listen((r) async {
        requests.add(
          jsonDecode(await utf8.decoder.bind(r).join()) as Map<String, dynamic>,
        );
        final reply = replies.removeAt(0);
        r.response.statusCode = reply.$1;
        r.response.write(jsonEncode(reply.$2));
        await r.response.close();
      });
    });
    test('staff setup separates the owner token from the device and never retries a grant',()async{
      replies.addAll([(200,{'code':'fixture'}),(503,{})]);
      await DeviceSeat.staff('shop',{'op':'issue'},ownerToken:'owner');
      expect(requests.single.containsKey('device'),isFalse);
      await expectLater(DeviceSeat.staff('shop',{'op':'bootstrap','tier':'A','code':'fixture'}),throwsA(isA<TemporaryLicenseFailure>()));
      expect(requests.length,2);
      expect(requests.last['device'],isNotEmpty);
      expect(requests.last['module'],'pos');
      expect(requests.last.containsKey('pin'),isFalse);
    });
    test(
      'malformed refresh cannot replace a working offline license',
      () async {
        replies.addAll([
          (200, seat),
          (200, {...seat, 'expiry': 'corrupt'}),
        ]);
        await DeviceSeat.reserve('store', 'pos', 'fixture');
        await expectLater(DeviceSeat.check('store', 'pos'), throwsStateError);
        expect(await DeviceSeat.cached('store', 'pos'), seat);
      },
    );
    tearDown(() async {
      await server.close(force: true);
    });
    for (final module in ['pos', 'cars']) {
      for (final status in [503, 504])
        test(
          '$module $status retries a lost seat response with the identical device and tenant',
          () async {
            replies.addAll([(status, {}), (200, seat)]);
            await DeviceSeat.reserve('shop name', module, 'fixture');
            expect(requests.length, 2);
            expect(requests.first, requests.last);
            expect(requests.first['tenant'], 'shop name');
            expect(requests.first['module'], module);
            expect(
              requests.first['device'],
              matches(RegExp(r'^[0-9a-f]{64}$')),
            );
            expect(await DeviceSeat.cached('shop name', module), seat);
          },
        );
    }
    test(
      'temporary outage keeps the old seat and a later revocation clears it',
      () async {
        replies.addAll([
          (200, seat),
          (503, {}),
          (503, {}),
          (403, {'reason': 'revoked'}),
        ]);
        await DeviceSeat.reserve('shop', 'pos', 'fixture');
        await expectLater(
          DeviceSeat.check('shop', 'pos'),
          throwsA(isA<TemporaryLicenseFailure>()),
        );
        expect(requests.length, 3);
        expect(await DeviceSeat.cached('shop', 'pos'), seat);
        await expectLater(
          DeviceSeat.check('shop', 'pos'),
          throwsA(isA<SeatDenied>()),
        );
        expect(requests.length, 4);
        expect(await DeviceSeat.cached('shop', 'pos'), isNull);
      },
    );
    test('capacity, inactive and wrong code are terminal', () async {
      for (final reason in ['capacity', 'inactive', 'activation']) {
        replies.add((403, {'reason': reason}));
        await expectLater(
          DeviceSeat.reserve('other', 'cars', 'fixture'),
          throwsA(isA<SeatDenied>()),
        );
      }
      expect(requests.length, 3);
      expect(await DeviceSeat.cached('other', 'cars'), isNull);
    });
  }, skip: endpoint != fixture);
}
