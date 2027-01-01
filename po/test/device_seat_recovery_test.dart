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
        r.response.headers.set('sb-request-id','00000000-0000-0000-0000-000000000123');
        r.response.write(jsonEncode(reply.$2));
        await r.response.close();
      });
    });
    test('an unconfirmed plan never reports success, 503 includes a safe timestamp and reference',()async{
      replies.addAll([(200,{}),(503,{}),(503,{})]);
      Future<void> save()=>DeviceSeat.configure(token:'fixture',tenant:'shop',module:'pos',tier:'B',capacity:2,active:true,code:'private-code',expiry:DateTime.utc(2030));
      await expectLater(save(),throwsStateError);
      await expectLater(save(),throwsA(isA<TemporaryLicenseFailure>()
        .having((e)=>e.requestId,'reference','00000000-0000-0000-0000-000000000123')
        .having((e)=>e.occurredAt.isUtc,'utc',true)
        .having((e)=>e.toString(),'private',isNot(contains('private-code')))));
      expect(requests,hasLength(3));
      expect(requests.last,requests[1]);
    });
    test('unpublished staff service is not treated as an expired subscription',()async{
      replies.add((404,{}));
      await expectLater(DeviceSeat.staff('shop',{'op':'list','table':'attendance'}),throwsA(isA<StateError>().having((e)=>e.message,'reason',contains('الدوام'))));
      expect(requests,hasLength(1));
    });
    test('plan conflicts do not retry as an outage',()async{
      for(final reason in ['pending_transfer','transfer_required']){
        replies.add((409,{'reason':reason}));
        await expectLater(DeviceSeat.configure(token:'fixture',tenant:'shop',module:'pos',tier:'B',capacity:2,active:true,code:'fixture',expiry:DateTime.utc(2030)),throwsA(isA<StateError>().having((e)=>e.message,'reason',contains('نقل'))));
      }
      expect(requests.length,2);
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
    test('D recovers an existing device without code and keeps its license during outages', () async {
      final identity = 'a' * 64;
      FlutterSecureStorage.setMockInitialValues({'seat_key_pos': identity});
      final d = {...seat, 'tier': 'D'};
      replies.addAll([(200, d), (503, {}), (503, {}), (500, {'reason':'activation'}), (403, {'reason':'revoked'})]);
      await DeviceSeat.check('shop', 'pos');
      await expectLater(DeviceSeat.check('shop', 'pos'), throwsA(isA<TemporaryLicenseFailure>()));
      expect(await DeviceSeat.cached('shop', 'pos'), d);
      await expectLater(DeviceSeat.check('shop', 'pos'), throwsStateError);
      expect(await DeviceSeat.cached('shop', 'pos'), d);
      await expectLater(DeviceSeat.check('shop', 'pos'), throwsA(isA<SeatDenied>()));
      expect(await DeviceSeat.cached('shop', 'pos'), isNull);
      expect(requests, hasLength(5));
      for (final request in requests) {
        expect(request['device'], identity);
        expect(request['code'], '');
        expect(request['tenant'], 'shop');
      }
    });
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
    test('tier notices are issued once per committed change',()async{
      replies.addAll([(200,seat),(200,{...seat,'tier':'D'}),(200,{...seat,'tier':'D'})]);
      await DeviceSeat.reserve('shop','pos','test');
      expect((await DeviceSeat.cached('shop','pos'))!['planNotice'],isNull);
      await DeviceSeat.check('shop','pos');
      final notice=(await DeviceSeat.cached('shop','pos'))!['planNotice'];
      expect(notice['from'],'B');
      expect(notice['to'],'D');
      await DeviceSeat.check('shop','pos');
      expect((await DeviceSeat.cached('shop','pos'))!['planNotice'],notice);
    });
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
