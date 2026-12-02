import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:cars_app/core/services/local_db_service.dart';
import 'package:cars_app/features/cars/data/car_contracts_repository.dart';
import 'package:shared_models/shared_models.dart';

void main(){
 test('paid A saves contracts locally and rejects Excel and expired writes',() async {
  final dir=await Directory.systemTemp.createTemp();
  final providers=ProviderContainer(overrides:[
    carsSupabaseServiceProvider.overrideWith((_)=>throw StateError('unexpected cloud access'))
  ]);
  addTearDown(() async {providers.dispose();await Hive.close();await dir.delete(recursive:true);});
  Hive.init(dir.path);
  Hive.registerAdapter(TenantModelAdapter());
  Hive.registerAdapter(CarContractModelAdapter());
  final tenants=await Hive.openBox<TenantModel>('tenants');
  await Hive.openBox<CarContractModel>('car_contracts');
  final tenant=TenantModel(id:'paid',name:'shop',adminIds:[],createdAt:DateTime(2026),
    isActive:true,isCarsEnabled:true,carsTier:'A',posTier:'D',carsExcelEnabled:true);
  await tenants.put(tenant.id,tenant);
  final repo=providers.read(carContractsRepositoryProvider);
  final item=CarContractModel(id:'c',tenantId:tenant.id,sellerName:'s',buyerName:'b',
    carModelName:'car',priceTotal:10,pricePaid:10,priceRemaining:0,createdAt:DateTime(2026));
  await repo.saveContract(tenant.id,item);
  expect(repo.getLocalContracts(tenant.id).single.id,item.id);
  expect(tenant.isCarsExcelAllowed,isFalse);
  await expectLater(repo.batchSaveContracts(tenant.id,[item]),throwsStateError);
  await tenants.put(tenant.id,tenant.copyWith(carsExpiryDate:DateTime(2000)));
  await expectLater(repo.deleteContract(tenant.id,item.id),throwsStateError);
  expect(repo.getLocalContracts(tenant.id),hasLength(1));
 });
}
