import 'dart:async';
import 'package:pos_app/features/customers/data/customer_repository.dart';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:pos_app/core/services/pos_transfer.dart';
import 'package:pos_app/features/debts/data/debt_repository.dart';
import 'package:gd_lan/transfer.dart';
import 'package:pos_app/features/reports/data/report_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pos_app/core/services/cashier_stock_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/core/models/sync_queue_item.dart';
import 'package:pos_app/features/sales/data/sales_repository.dart';
import 'package:pos_app/core/services/firestore_rest_service.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';

// Mock PathProvider for Hive
class MockPathProviderPlatform extends Fake with MockPlatformInterfaceMixin implements PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async => '.';
}

// Mock REST Service to simulate offline or background processing
class MockFirestoreRestService extends FirestoreRestService {
  MockFirestoreRestService() : super(projectId: 'test', apiKey: 'test');
  
  bool failNextRequest = false;
  Future<List<Map<String,dynamic>>> Function(String)? query;
  @override
  Future<List<Map<String,dynamic>>> runQuery(String collectionId, Map<String,dynamic> structuredQuery) async =>
      await query?.call(collectionId) ?? [];
  
  @override
  Future<void> setDocument(String path, Map<String, dynamic> data, {bool isUpdate = false}) async {
    if (failNextRequest) {
      throw Exception('Network Error: Simulated offline mode');
    }
    // Simulate successful save
  }
}

class MockTenantIdNotifier extends TenantIdNotifier {
  @override
  String build() => 'tenant_1';
}


void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'stock_linked_tenant_1': true});
    PathProviderPlatform.instance = MockPathProviderPlatform();
    // Initialize Hive for testing
    final directory = await Directory.systemTemp.createTemp('pos-sales-test-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    
    // Register Adapters
    Hive.registerAdapter(AttendanceModelAdapter());
    Hive.registerAdapter(StaffMemberModelAdapter());
    Hive.registerAdapter(PosRoleModelAdapter());
    Hive.registerAdapter(ProductModelAdapter());
    Hive.registerAdapter(ProductVariantAdapter());
    Hive.registerAdapter(ProductStorageLocationAdapter());
    Hive.registerAdapter(CustomerModelAdapter());
    Hive.registerAdapter(TenantModelAdapter());
    Hive.registerAdapter(SalesInvoiceModelAdapter());
    Hive.registerAdapter(SalesItemAdapter());
    Hive.registerAdapter(SalesInvoiceStatusAdapter());
    Hive.registerAdapter(SyncActionAdapter());
    Hive.registerAdapter(SyncQueueItemAdapter());

    Hive.registerAdapter(PurchaseInvoiceModelAdapter());
    Hive.registerAdapter(PurchaseInvoiceStatusAdapter());
    await Hive.openBox<SupplierModel>('suppliers');
    await Hive.openBox<AttendanceModel>('attendance');
    await Hive.openBox<StaffMemberModel>('staff');
    await Hive.openBox<PosRoleModel>('roles');
    await Hive.openBox<String>('debt_history');
    await Hive.openBox<ExpenseModel>('expenses');
    await Hive.openBox<PurchaseInvoiceModel>('purchases');
    await Hive.openBox<CategoryModel>('categories');
    // Open required boxes
    await Hive.openBox<ProductModel>('products');
    await Hive.openBox<CustomerModel>('customers');
    await Hive.openBox<TenantModel>('tenants');
    await Hive.openBox<SalesInvoiceModel>('sales');
    await Hive.openBox<SyncQueueItem>('sync_queue');
  });

  tearDown(() async {
    await Hive.box<ProductModel>('products').clear();
    await Hive.box<CustomerModel>('customers').clear();
    await Hive.box<TenantModel>('tenants').clear();
    await Hive.box<SalesInvoiceModel>('sales').clear();
    await Hive.box<SyncQueueItem>('sync_queue').clear();
  });

  test('a customer in another store cannot be changed, deleted or credited', () async {
    final scope=ProviderContainer();
    addTearDown(scope.dispose);
    final repo=scope.read(customerRepositoryProvider);
    final box=Hive.box<CustomerModel>('customers');
    final a=CustomerModel(id:'same',tenantId:'first',name:'A',phoneNumber:'',createdAt:DateTime(2026));
    await box.put('same',a);
    final b=a.copyWith(tenantId:'second',name:'B');
    await expectLater(repo.updateCustomer('second',b),throwsStateError);
    await expectLater(repo.addCustomer('second',b),throwsStateError);
    await expectLater(repo.updateCustomerPoints('second','same',2),throwsStateError);
    await expectLater(repo.deleteCustomer('second','same'),throwsStateError);
    expect(box.get('same'),a);
    expect(Hive.box<SyncQueueItem>('sync_queue').isEmpty,isTrue);
  });

  test('a late response cannot undo a local edit, revive a pending deletion or replace a different shop',() async {
    const shop='tenant_1';
    final rest=MockFirestoreRestService();
    final scope=ProviderContainer(overrides:[firestoreRestServiceProvider.overrideWithValue(rest)]);
    addTearDown(scope.dispose);
    final repo=scope.read(customerRepositoryProvider);
    final box=Hive.box<CustomerModel>('customers');
    final queue=Hive.box<SyncQueueItem>('sync_queue');
    await Hive.box<TenantModel>('tenants').put(shop,TenantModel(id:shop,name:'shop',posTier:'D',isPosEnabled:true,adminIds:const [],createdAt:DateTime(2026)));
    final a=CustomerModel(id:'a',tenantId:shop,name:'A',phoneNumber:'',createdAt:DateTime(2026),balance:15);
    final b=a.copyWith(id:'b');
    final foreign=a.copyWith(id:'c',tenantId:'another');
    await box.putAll({'a':a,'b':b,'c':foreign});
    await repo.deleteCustomer(shop,'b');
    expect(queue.values.single.data['tenantId']??queue.values.single.data['_queueTenant'],shop);
    final wait=Completer<List<Map<String,dynamic>>>();
    rest.query=(table)async=>table=='customers'?await wait.future:[];
    final refresh=repo.refreshCustomers(shop);
    await queue.clear();
    await repo.updateCustomer(shop,a.copyWith(balance:99));
    await queue.clear();
    wait.complete([a.toJson(),b.toJson(),a.copyWith(id:'c').toJson(),a.copyWith(id:'d').toJson(),foreign.copyWith(id:'e').toJson()]);
    await refresh;
    expect(box.get('a')?.balance,99);
    expect(box.containsKey('b'),isFalse);
    expect(box.get('c'),foreign);
    expect(box.get('d')?.tenantId,shop);
    expect(box.containsKey('e'),isFalse);
  });

  test('matching local IDs never cross shops when reading, charging or refunding', () async {
    final container = ProviderContainer(overrides: [
      firestoreRestServiceProvider.overrideWithValue(MockFirestoreRestService()),
      tenantIdProvider.overrideWith(() => MockTenantIdNotifier()),
    ]);
    addTearDown(container.dispose);
    final repo = container.read(salesRepositoryProvider);
    const shop='tenant_1';
    final sales=Hive.box<SalesInvoiceModel>('sales');
    final customers=Hive.box<CustomerModel>('customers');
    const item=SalesItem(productId:'p',productName:'sample',quantity:1,unitPrice:100);
    final sale=SalesInvoiceModel(id:'sale',tenantId:shop,customerId:'c',sessionName:'shift',receiptNumber:'R1',date:DateTime.now(),items:const [item],totalAmount:100,paidAmount:100,status:SalesInvoiceStatus.finalized);
    await customers.put('c',CustomerModel(id:'c',tenantId:'other',name:'private',phoneNumber:'',createdAt:DateTime(2026),balance:10));
    expect(await repo.getCustomerById(shop,'c'),isNull);
    await expectLater(repo.saveInvoice(shop,sale),throwsStateError);
    await expectLater(repo.processReturnAndExchange(tenantId:shop,originalInvoice:sale,
      returnedItems:const [item], exchangeItems:const [],totalReturnAmount:100,totalExchangeAmount:0),throwsStateError);
    expect(customers.get('c')!.balance,10);
    await customers.clear();
    await sales.put('sale',sale.copyWith(tenantId:'other'));
    await expectLater(repo.saveInvoice(shop,sale),throwsStateError);
    expect(sales.get('sale')!.tenantId,'other');
    await sales.clear();
    await Hive.box<ProductModel>('products').put('p',const ProductModel(id:'p',tenantId:'other',name:'private',description:'',category:'c',price:100,purchasePrice:40,stockQuantity:10));
    await expectLater(repo.saveInvoice(shop,sale),throwsStateError);
    expect(sales.isEmpty,isTrue);
    expect(Hive.box<SyncQueueItem>('sync_queue').isEmpty,isTrue);
  });

  test('exchange posts only one price difference and never reuses sale discounts or points', () async {
    final container = ProviderContainer(overrides: [
      firestoreRestServiceProvider.overrideWithValue(MockFirestoreRestService()),
      tenantIdProvider.overrideWith(() => MockTenantIdNotifier()),
    ]);
    addTearDown(container.dispose);
    final repo = container.read(salesRepositoryProvider);
    const shop='tenant_1';
    final sales=Hive.box<SalesInvoiceModel>('sales');
    final customers=Hive.box<CustomerModel>('customers');
    const item=SalesItem(productId:'p',productName:'sample',quantity:1,unitPrice:100);
    final sale=SalesInvoiceModel(id:'sale',tenantId:shop,customerId:'c',sessionName:'shift',receiptNumber:'R1',date:DateTime.now(),items:const [item],totalAmount:100,paidAmount:100,status:SalesInvoiceStatus.finalized);
    await customers.put('c',CustomerModel(id:'c',tenantId:shop,name:'buyer',phoneNumber:'',createdAt:DateTime(2026),balance:10));
    const replacement=SalesItem(productId:'q',productName:'new',quantity:1,unitPrice:150);
    await repo.processReturnAndExchange(tenantId:shop,originalInvoice:sale.copyWith(discountAmount:4,pointsRedeemed:2),
      returnedItems:const [item],exchangeItems:const [replacement],totalReturnAmount:100,totalExchangeAmount:150);
    expect(customers.get('c')!.balance,60);
    expect(sales.length,2);
    expect(sales.values.every((i)=>i.discountAmount==0 && i.pointsRedeemed==0),isTrue);
  });

  test('zero price returns are recorded, and the same unit cannot be returned twice', () async {
    final container = ProviderContainer(overrides: [
      firestoreRestServiceProvider.overrideWithValue(MockFirestoreRestService()),
      tenantIdProvider.overrideWith(() => MockTenantIdNotifier()),
    ]);
    addTearDown(container.dispose);
    final repo = container.read(salesRepositoryProvider);
    const shop='tenant_1';
    final sales=Hive.box<SalesInvoiceModel>('sales');
    final customers=Hive.box<CustomerModel>('customers');
    const item=SalesItem(productId:'p',productName:'sample',quantity:1,unitPrice:100);
    final sale=SalesInvoiceModel(id:'sale',tenantId:shop,customerId:'c',sessionName:'shift',receiptNumber:'R1',date:DateTime.now(),items:const [item],totalAmount:100,paidAmount:100,status:SalesInvoiceStatus.finalized);
    const free=SalesItem(productId:'p',productName:'gift',quantity:1,unitPrice:0,warehouseName:'B');
    final source=sale.copyWith(items:const [free],totalAmount:0,paidAmount:0);
    Future<void> refund(SalesItem unit)=>repo.processReturnAndExchange(tenantId:shop,originalInvoice:source,
      returnedItems:[unit],exchangeItems:const [],totalReturnAmount:0,totalExchangeAmount:0);
    await expectLater(refund(item),throwsStateError);
    final first=refund(free);
    await expectLater(refund(free),throwsStateError);
    await first;
    await expectLater(refund(free),throwsStateError);
    expect(sales.values.single.items.single.warehouseName,'B');
    expect(sales.values.single.totalAmount,0);
    expect(customers.isEmpty,isTrue);
  });

  test('return from warehouse B credits only B and only the unspent exchange amount', () async {
    final container = ProviderContainer(overrides: [
      firestoreRestServiceProvider.overrideWithValue(MockFirestoreRestService()),
      tenantIdProvider.overrideWith(() => MockTenantIdNotifier()),
    ]);
    addTearDown(container.dispose);
    final repo = container.read(salesRepositoryProvider);
    const shop='tenant_1';
    final sales=Hive.box<SalesInvoiceModel>('sales');
    final customers=Hive.box<CustomerModel>('customers');
    const item=SalesItem(productId:'p',productName:'sample',quantity:1,unitPrice:100);
    final sale=SalesInvoiceModel(id:'sale',tenantId:shop,customerId:'c',sessionName:'shift',receiptNumber:'R1',date:DateTime.now(),items:const [item],totalAmount:100,paidAmount:100,status:SalesInvoiceStatus.finalized);
    await customers.put('c',CustomerModel(id:'c',tenantId:shop,name:'buyer',phoneNumber:'',createdAt:DateTime(2026),balance:40));
    final products=Hive.box<ProductModel>('products');
    await products.put('p',const ProductModel(id:'p',tenantId:shop,name:'sample',category:'c',description:'',price:100,stockQuantity:7,
        variants:[ProductVariant(color:'Blue',size:'S',stock:7,storageLocations:[
          ProductStorageLocation(warehouseName:'A',quantity:4),
          ProductStorageLocation(warehouseName:'B',quantity:3),
        ])]));
    const bought=SalesItem(productId:'p',productName:'sample',quantity:2,unitPrice:100,
        warehouseName:'B',variantColor:'Blue',variantSize:'S',shelf:'2',batchNumber:'lot');
    final line=returnedLine(bought,item.quantity);
    const replacement=SalesItem(productId:'q',productName:'new',quantity:1,unitPrice:70);
    await repo.processReturnAndExchange(tenantId:shop,originalInvoice:sale.copyWith(items:const [bought],totalAmount:200,paidAmount:200),
      returnedItems:[line],exchangeItems:const [replacement],totalReturnAmount:100,totalExchangeAmount:70);
    expect(customers.get('c')!.balance,10);
    expect(sales.values.singleWhere((i)=>i.isReturned).items.single.batchNumber,'lot');
    expect(products.get('p')!.variants.single.storageLocations.map((l)=>l.quantity),[4,4]);
  });

  testWidgets('staff and role survive a repeatable tier transfer', (tester) async {
    late WidgetRef scope;
    await tester.pumpWidget(ProviderScope(child: Consumer(builder: (_, ref, child) {
      scope = ref;
      return const SizedBox();
    })));
    await tester.runAsync(() async {
      final transfer = PosTransfer(scope, 't');
      final staff = Hive.box<StaffMemberModel>('staff');
      final roles = Hive.box<PosRoleModel>('roles');
      await staff.put('s', StaffMemberModel(id: 's', tenantId: 't', name: 'test', roleName: 'reports', createdAt: DateTime(2025)));
      await roles.put('t/r', const PosRoleModel(id: 'r', tenantId: 't', name: 'reports', permissions: ['viewReports']));
      final clock=Hive.box<AttendanceModel>('attendance');
      final open=AttendanceModel(id:'p',tenantId:'t',staffId:'s',staffName:'test',checkIn:DateTime(2026));
      final closed=open.copyWith(id:'c',checkOut:DateTime(2026,1,1,12));
      await clock.putAll({'t/p':open,'t/c':closed,'other/p':open.copyWith(tenantId:'other')});
      final rows = await transfer.read(false);
      await clock.deleteAll(['t/p','t/c']);
      expect(rows.map((r) => r['collection']), unorderedEquals(['staff','roles','attendance','attendance']));
      await staff.clear();
      await roles.clear();
      await transfer.save(rows, false);
      await transfer.save(rows, false);
      expect(fingerprint(await transfer.read(false)),fingerprint(rows));
      expect(staff.get('t/s')!.roleName,roles.get('t/r')!.name);
      expect(clock.get('t/p'),open);
      expect(clock.get('t/c'),closed);
      expect(clock.get('other/p')!.tenantId,'other');
      final next=rows.map((r)=>r['id']=='p'?{...r,'body':closed.copyWith(id:'p').toJson()}:r).toList();
      final extra={'id':'new','collection':'attendance','body':open.copyWith(id:'new').toJson()};
      await expectLater(transfer.save([extra,...rows],false),throwsStateError);
      expect(clock.containsKey('t/new'),isFalse);
      await transfer.save([extra,...next],false);
      expect(clock.get('t/p')!.checkOut,closed.checkOut);
      await expectLater(transfer.save([extra,...rows],false),throwsStateError);
      await clock.clear();
      await staff.clear();
      await roles.clear();
    });
  });

  testWidgets('offline balance and ledger survive transfer retries and reject overwrite',(tester)async{
    late WidgetRef scope;
    await tester.pumpWidget(ProviderScope(child:Consumer(builder:(_,ref,child){scope=ref;return const SizedBox();})));
    await tester.runAsync(()async{
    final box=Hive.box<CustomerModel>('customers');
    final history=Hive.box<String>('debt_history');
    await box.put('c',CustomerModel(id:'c',tenantId:'t',name:'demo',phoneNumber:'',createdAt:DateTime(2026),balance:10));
    await DebtRepository(MockFirestoreRestService(),null,'t').recordCustomerPayment('t','c',4);
    final transfer=PosTransfer(scope,'t');
    final rows=await transfer.read(false);
    expect(rows.length,2);
    await box.clear();await history.clear();
    await transfer.save(rows,false);
    await transfer.save(rows,false);
    expect(fingerprint(await transfer.read(false)),fingerprint(rows));
    expect(box.get('c')!.balance,6);
    expect(history.length,1);
    await box.put('c',box.get('c')!.copyWith(balance:5));
    await expectLater(transfer.save(rows,false),throwsStateError);
    expect(box.get('c')!.balance,5);
    await history.clear();
    });
  });

  test('report reconciles partial refunds and discounts through the last millisecond', () async {
    final day = DateTime(2026, 11, 20);
    final sales = Hive.box<SalesInvoiceModel>('sales');
    await Hive.box<ProductModel>('products').put('p', const ProductModel(id:'p',tenantId:'test',name:'Shirt',description:'',category:'Clothes',price:100,purchasePrice:40,stockQuantity:10));
    final invoice = SalesInvoiceModel(id:'sale',receiptNumber:'1',tenantId:'test',date:day,sessionName:'online',totalAmount:190,paidAmount:150,items:const [SalesItem(productId:'p',productName:'Shirt',quantity:2,unitPrice:100)]);
    await sales.put('sale', invoice);
    await sales.put('refund', invoice.copyWith(isReturned:true,totalAmount:95,paidAmount:95,date:DateTime(2026,11,20,23,59,59,999),items:const [SalesItem(productId:'p',productName:'Shirt',quantity:1,unitPrice:100)]));
    await sales.put('draft', invoice.copyWith(status:SalesInvoiceStatus.draft));
    await sales.put('tomorrow', invoice.copyWith(date:DateTime(2026,11,21)));
    final purchases = Hive.box<PurchaseInvoiceModel>('purchases');
    final purchase = PurchaseInvoiceModel(id:'purchase',tenantId:'test',supplierId:'s',items:[],totalAmount:100,paidAmount:35,date:day);
    await purchases.put('purchase',purchase);
    await purchases.put('draft',purchase.copyWith(status:PurchaseInvoiceStatus.draft));
    final result=await ReportRepository(MockFirestoreRestService()).getFinancialReport('test',start:day,end:day);
    expect(result.salesCount,1);
    expect(result.totalSales,95);
    expect(result.salesPayments,55);
    expect(result.totalPurchases,100);
    expect(result.purchasePayments,35);
    expect(result.onlineSales,95);
    expect(result.grossProfit,55);
    expect(result.profitByProduct['Shirt'],55);
    expect(result.salesTrend.values.single,95);
    expect(result.profitTrend.values.single,55);
    expect(result.salesByProduct['Shirt'],1);
  });

  test('Sales Invoice creation adds data to local box and Sync Queue', () async {
    // Setup initial data
    final productBox = Hive.box<ProductModel>('products');
    final customerBox = Hive.box<CustomerModel>('customers');
    final tenantBox = Hive.box<TenantModel>('tenants');
    
    await productBox.put('prod_1', ProductModel(
      id: 'prod_1',
      name: 'Test Product',
      barcode: '123',
      price: 1000,
      stockQuantity: 10,
      category: 'General',
      description: 'Test Description',
      tenantId: 'tenant_1',
    ));

    await customerBox.put('cust_1', CustomerModel(
      id: 'cust_1',
      name: 'Test Customer',
      phoneNumber: '07700000000',
      tenantId: 'tenant_1',
      createdAt: DateTime.now(),
    ));

    await tenantBox.put('tenant_1', TenantModel(
      id: 'tenant_1',
      name: 'Test Tenant',
      posTier: 'C',
      isPosEnabled: true,
      posExpiryDate: DateTime.now().add(const Duration(days:10)),
      adminIds: const ['admin_1'],
      createdAt: DateTime.now(),
    ));

    // Setup ProviderContainer with Mock
    final container = ProviderContainer(
      overrides: [
        firestoreRestServiceProvider.overrideWithValue(MockFirestoreRestService()),
        tenantIdProvider.overrideWith(() => MockTenantIdNotifier()),
      ],
    );

    final salesRepository = container.read(salesRepositoryProvider);

    // Create a new Invoice
    final newInvoice = SalesInvoiceModel(
      id: '', // Empty ID, should be generated
      receiptNumber: '',
      tenantId: 'tenant_1',
      addedById: 'staff_1',
      sessionName: 'shift_1',
      customerId: 'cust_1',
      items: const [
        SalesItem(
          productId: 'prod_1',
          productName: 'Test Product',
          quantity: 2,
          unitPrice: 1000,
        ),
      ],
      totalAmount: 2000,
      paidAmount: 2000,
      date: DateTime.now(),
      status: SalesInvoiceStatus.finalized,
    );

    // Act
    expect(await salesRepository.saveInvoice('tenant_1', newInvoice), contains('تنتظر المزامنة'));

    // Assert: Local Sales Box
    final salesBox = Hive.box<SalesInvoiceModel>('sales');
    expect(salesBox.length, 1, reason: 'Invoice should be saved locally');
    
    final savedInvoice = salesBox.values.first;
    expect(savedInvoice.totalAmount, 2000);

    // Assert: Local Product Box updated (Stock deduced)
    final updatedProduct = productBox.get('prod_1');
    expect(updatedProduct!.stockQuantity, 8, reason: 'Stock should be reduced from 10 to 8');

    // Assert: Sync Queue
    final syncQueueBox = Hive.box<SyncQueueItem>('sync_queue');
    
    // We expect 3 items in the sync queue:
    // 1. The Sales Invoice
    // 2. The Updated Product
    // 3. The Updated Customer
    expect(syncQueueBox.length, 3, reason: 'Sync queue should have Invoice, Product, and Customer updates');

    final queueItems = syncQueueBox.values.toList();
    final invoiceSyncItem = queueItems.firstWhere((item) => item.collectionPath.startsWith('sales_invoices/'));
    final movements = invoiceSyncItem.data['_stockMovements'] as List;
    expect(movements.single['product'], 'prod_1');
    expect(movements.single['delta'], -2);
    expect(movements.single['operation'], CashierStockService.movements(savedInvoice, (id) => productBox.get(id)).single['operation']);
    expect(invoiceSyncItem.action, SyncAction.create);
    expect(invoiceSyncItem.data['totalAmount'], 2000);

    final productSyncItem = queueItems.firstWhere((item) => item.collectionPath.startsWith('products/'));
    expect(productSyncItem.action, SyncAction.update);
    expect(productSyncItem.data['stockQuantity'], 8);

    print('✅ Test Passed: Invoice successfully created locally and queued for synchronization.');
  });
}
