import 'dart:convert';
import 'package:cars_app/core/services/firestore_rest_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  final rest = FirestoreRestService(projectId:'test',apiKey:'test',authToken:'test');
  final doc={'name':'projects/test/databases/(default)/documents/tenants/test shop','fields':{
      'carsActivationCode':{'stringValue':'CAR-TEST'},
      'isActive':{'booleanValue':true},'isCarsEnabled':{'booleanValue':true},
      'carsExpiryDate':{'timestampValue':'2037-01-01T00:00:00Z'},
      'name':{'stringValue':'سيارات'} }};
  MockClient mock(Object data,[int status=200]) => MockClient((request) async {
    expect(request.headers['Authorization'],'Bearer test');
    return http.Response.bytes(utf8.encode(jsonEncode(data)),status);
  });
  test('lookup, refresh and expiry',()async{
    final raw=await rest.carsLicense(code:'CAR-TEST',client:mock([{'document':doc}]));
    final shop=TenantModel.fromJson(raw!);
    expect(shop.id,'test shop');expect(shop.name,'سيارات');
    expect(shop.hasActiveCarsSubscription,isTrue);
    expect(shop.carsExpiryDate!.year,2037);
    expect(await rest.carsLicense(id:shop.id,client:mock(doc)),raw);
  });
  test('refuse missing, ambiguous, mismatched and denied responses',()async{
    expect(await rest.carsLicense(code:'bad',client:mock([{}])),isNull);
    await expectLater(rest.carsLicense(code:'bad',client:mock([{'document':doc}])),throwsFormatException);
    await expectLater(rest.carsLicense(code:'CAR-TEST',client:mock([{'document':doc},{'document':doc}])),throwsFormatException);
    await expectLater(rest.carsLicense(code:'bad',client:mock({},403)),throwsStateError);
  });
}
