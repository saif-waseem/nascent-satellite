import 'dart:io';
import 'package:cars_app/features/cars/data/car_contracts_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:gd_lan/transfer.dart';

void main(){
  test('car transfer keeps numbers, amounts and rejects cross-store contracts',()async{
    final dir=await Directory.systemTemp.createTemp('car-test-');
    final scope=ProviderContainer();
    addTearDown(()async{scope.dispose();await Hive.close();await dir.delete(recursive:true);});
    Hive.init(dir.path);
    Hive.registerAdapter(CarContractModelAdapter());
    final box=await Hive.openBox<CarContractModel>('car_contracts');
    final t=CarTransfer(scope.read(carContractsRepositoryProvider),'shop','A');
    final c=CarContractModel(id:'x',tenantId:'shop',contractNumber:'24',sellerName:'A',buyerName:'B',carModelName:'C',priceTotal:12,pricePaid:8,priceRemaining:4,createdAt:DateTime(2026));
    await box.put(c.id,c);
    final rows=await t.read(false);
    await box.clear();
    await t.save(rows,false);
    await t.save(rows,false);
    expect(box.length,1);
    expect(box.get('x')!.contractNumber,'24');
    expect(box.get('x')!.priceRemaining,4);
    expect(fingerprint(await t.read(false)),fingerprint(rows));
    rows.first['body']['tenantId']='other';
    await expectLater(t.save(rows,false),throwsStateError);
  });
}