import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:convert';
import 'package:pos_app/features/staff/presentation/widgets/shift_requirement_tile.dart';
import 'package:pos_app/features/staff/data/shift_repository.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_models/shared_models.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/core/providers/permissions_provider.dart';
import 'package:pos_app/features/sales/presentation/providers/sales_pos_provider.dart';
import 'package:pos_app/features/sales/presentation/screens/sales_management_screen.dart';
import 'package:pos_app/features/products/presentation/screens/product_form_screen.dart';
import 'package:pos_app/features/products/presentation/providers/category_provider.dart';
import 'package:pos_app/features/suppliers/presentation/providers/suppliers_provider.dart';
import 'package:pos_app/features/products/data/product_repository.dart';

class LocalProducts extends Fake implements ProductRepository {
  @override
  Future<List<ProductModel>> getProducts(
    String tenantId, {
    int limit = 50,
  }) async => [
    for (final tenant in ['a', 'b'])
      ProductModel(
        id: 'p$tenant',
        tenantId: tenant,
        name: 'مادة $tenant',
        category: 'عام',
        description: '',
        price: 100,
        barcode: '101',
        stockQuantity: 30,
      ),
  ];
}

Future<ProviderContainer> setup({
  bool manager = false,
  bool noShift = false,
}) async {
  SharedPreferences.setMockInitialValues({'tenant_id': 'a'});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeShiftFutureProvider((
        tenantId: 'a',
        staffId: 'worker',
      )).overrideWith(
        (ref) async => noShift
            ? null
            : ShiftSessionModel(
                id: 's',
                tenantId: 'a',
                staffId: 'worker',
                staffName: 'Test',
                startTime: DateTime(2026),
                openingBalance: 0,
              ),
      ),
      tenantProvider.overrideWith((_) async => null),
      warehousesMetaProvider.overrideWith((_) async => []),
      availableWarehousesProvider.overrideWith((_) async => ['Main']),
      categoriesProvider.overrideWith((_) => Stream.value(<CategoryModel>[])),
      suppliersFutureProvider.overrideWith((_) async => []),
      permissionsProvider.overrideWithValue(<PosPermission>{
        if (manager) PosPermission.manageSettings,
      }),
      productRepositoryProvider.overrideWithValue(LocalProducts()),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

const review = bool.fromEnvironment('POS_CAPTURE');
final preview = GlobalKey();
Future<void> capture(WidgetTester t, String name) async {
  if (!review) return;
  await t.pumpAndSettle();
  final boundary =
      preview.currentContext!.findRenderObject() as RenderRepaintBoundary;
  await t.runAsync(() async {
    final img = await boundary.toImage();
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    await File(
      '${Directory.systemTemp.path}/pos014-$name.png',
    ).writeAsBytes(data!.buffer.asUint8List());
    img.dispose();
  });
}

Widget host(ProviderContainer c, Widget body) => UncontrolledProviderScope(
  container: c,
  child: MaterialApp(
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      fontFamily: review ? 'Cairo' : null,
    ),
    home: RepaintBoundary(
      key: preview,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: body),
      ),
    ),
  ),
);
void size(WidgetTester tester, double w, double h) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(w, h);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (review) {
    setUpAll(() async {
      await (FontLoader(
        'Cairo',
      )..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))).load();
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    });
  }
  test(
    'checkout cannot be started twice and changing buyer clears redeemed points',
    () async {
      final c = await setup();
      final lock = c.read(checkoutBusyProvider.notifier);
      expect(lock.begin(), isTrue);
      expect(lock.begin(), isFalse);
      lock.finish();
      final m = c.read(salesSessionProvider.notifier);
      m.setCustomer('x', 'عميل');
      m.setLoyaltyPoints(7, 7);
      m.setCustomer(null, null);
      expect(c.read(salesSessionProvider).activeInvoice.customerId, isNull);
      expect(c.read(salesSessionProvider).activeInvoice.pointsRedeemed, 0);
    },
  );
  test(
    'distinct batches and price levels survive discount and restart',
    () async {
      final c = await setup();
      final m = c.read(salesSessionProvider.notifier);
      void add(String lot, double price) => m.addItemToActive(
        SalesItem(
          productId: 'p',
          productName: 'a',
          unitPrice: price,
          quantity: 1,
          batchNumber: lot,
          shelf: '1',
          box: '2',
          expiryDate: DateTime(2030),
        ),
      );
      add('one', 100);
      add('two', 100);
      add('two', 95);
      m.updateItemDiscount(0, 5);
      c.invalidate(salesSessionProvider);
      final items = c.read(salesSessionProvider).activeInvoice.items;
      expect(items.length, 3);
      expect(items.first.batchNumber, 'one');
      expect(items.first.shelf, '1');
      expect(items.first.expiryDate, DateTime(2030));
    },
  );
  test('close by id, active identity, restart and tenant changes', () async {
    final c = await setup();
    final m = c.read(salesSessionProvider.notifier);
    m.addSession();
    m.addSession();
    final selected = c.read(salesSessionProvider).activeInvoice.id;
    m.closeSession(0);
    expect(c.read(salesSessionProvider).activeInvoice.id, selected);
    m.addSession();
    expect(
      c
          .read(salesSessionProvider)
          .sessions
          .map((s) => s.sessionName)
          .toSet()
          .length,
      3,
    );
    final last = c.read(salesSessionProvider).activeInvoice.id;
    m.closeById(selected);
    m.closeById(selected);
    expect(c.read(salesSessionProvider).activeInvoice.id, last);
    m.closeSession(0);
    m.closeById(last);
    c.invalidate(salesSessionProvider);
    final draft = c.read(salesSessionProvider).activeInvoice;
    expect(draft.id, isNot(last));
    FlutterSecureStorage.setMockInitialValues({
      'seat_key_pos': 'fixture',
      for (final id in ['a','b'])
        'seat/pos/$id': '{"allowed":true,"tier":"D","expiry":"2099-01-01T00:00:00Z"}',
    });
    await c.read(tenantIdProvider.notifier).setTenantId('b');
    expect(c.read(salesSessionProvider).activeInvoice.tenantId, 'b');
    await c.read(tenantIdProvider.notifier).setTenantId('a');
    expect(c.read(salesSessionProvider).activeInvoice.id, draft.id);
  });
  testWidgets('visible tabs on a narrow display keep drafts until confirmed', (
    t,
  ) async {
    size(t, 360, 690);
    final c = await setup();
    await t.pumpWidget(host(c, InvoiceTabs(table: false, toggle: () {})));
    await t.pumpAndSettle();
    await t.tap(find.text('فاتورة جديدة'));
    await t.pumpAndSettle();
    c.read(salesSessionProvider.notifier).setCustomer('x', 'زبون');
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('إغلاق فاتورة 2'));
    await t.pumpAndSettle();
    await t.tap(find.text('رجوع'));
    await t.pumpAndSettle();
    expect(c.read(salesSessionProvider).sessions.length, 2);
    await t.tap(find.byTooltip('إغلاق فاتورة 2'));
    await t.pumpAndSettle();
    await t.tap(find.text('حذف المسودة'));
    await t.pumpAndSettle();
    expect(c.read(salesSessionProvider).sessions.length, 1);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'manager can require a shift only on the current register and shop',
    (t) async {
      size(t, 960, 540);
      final c = await setup(manager: true, noShift: true);
      final prefs = c.read(sharedPreferencesProvider);
      await prefs.setBool('pos.table.a', true);
      c
          .read(currentStaffProvider.notifier)
          .set(
            StaffMemberModel(
              id: 'worker',
              tenantId: 'a',
              name: 'Test',
              roleName: 'admin',
              createdAt: DateTime(2026),
            ),
          );
      Future<void> show(Widget view) async {
        await t.pumpWidget(host(c, view));
        await t.pumpAndSettle();
      }

      await show(const POSCheckoutView());
      expect(t.widget<CompactSale>(find.byType(CompactSale)).shiftId, isNull);
      await show(const ShiftRequirementTile());
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      expect(prefs.getBool(shiftRequirementKey('a')), true);
      expect(prefs.getBool(shiftRequirementKey('b')), isNull);
      await show(const POSCheckoutView());
      expect(find.text('بدء الشفت الآن'), findsOneWidget);
      await show(const ShiftRequirementTile());
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      await show(const POSCheckoutView());
      expect(find.byType(CompactSale), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'employee cannot change policy and legacy open shift remains linked',
    (t) async {
      size(t, 960, 540);
      final c = await setup();
      final prefs = c.read(sharedPreferencesProvider);
      await prefs.setBool('pos.table.a', true);
      await prefs.setString(
        'active_shift_session',
        jsonEncode(
          ShiftSessionModel(
            id: 'previous',
            tenantId: 'a',
            staffId: 'worker',
            staffName: 'Test',
            startTime: DateTime(2026),
            openingBalance: 12,
          ).toJson(),
        ),
      );
      expect(ShiftRepository.cachedShift(prefs, 'b', 'worker'), isNull);
      expect(ShiftRepository.cachedShift(prefs, 'a', 'other'), isNull);
      c
          .read(currentStaffProvider.notifier)
          .set(
            StaffMemberModel(
              id: 'worker',
              tenantId: 'a',
              name: 'Test',
              roleName: 'cashier',
              createdAt: DateTime(2026),
            ),
          );
      await t.pumpWidget(host(c, const ShiftRequirementTile()));
      expect(find.byType(Switch), findsNothing);
      await t.pumpWidget(host(c, const POSCheckoutView()));
      await t.pumpAndSettle();
      expect(
        t.widget<CompactSale>(find.byType(CompactSale)).shiftId,
        'previous',
      );
    },
  );

  testWidgets('table sells into current draft only, at 960 width', (t) async {
    size(t, 960, 540);
    final c = await setup();
    await c.read(sharedPreferencesProvider).setBool('pos.table.a', true);
    await t.pumpWidget(host(c, const POSCheckoutView()));
    await t.pumpAndSettle();
    expect(find.byType(CompactSale), findsNothing);
    c
        .read(currentStaffProvider.notifier)
        .set(
          StaffMemberModel(
            id: 'worker',
            tenantId: 'a',
            name: 'Test',
            roleName: 'cashier',
            createdAt: DateTime(2026),
          ),
        );
    await t.pumpAndSettle();
    expect(find.byType(CompactSale), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'العدد'), '3');
    await t.enterText(
      find.widgetWithText(TextField, 'اسم المادة أو الباركود'),
      '101',
    );
    await t.tap(find.text('إضافة للقائمة'));
    await t.pumpAndSettle();
    final draft = c.read(salesSessionProvider).activeInvoice;
    expect(draft.items.single.productId, 'pa');
    expect(draft.totalAmount, 300);
    await capture(t, 'invoice');
    await t.tap(find.text('فاتورة جديدة'));
    await t.pumpAndSettle();
    expect(c.read(salesSessionProvider).activeInvoice.items, isEmpty);
    await t.tap(find.text('فاتورة 1'));
    await t.pumpAndSettle();
    expect(c.read(salesSessionProvider).activeInvoice.totalAmount, 300);
    expect(t.takeException(), isNull);
  });
  testWidgets('small screen compact entry refuses invalid opening quantities', (
    t,
  ) async {
    size(t, 360, 680);
    final c = await setup();
    await c.read(sharedPreferencesProvider).setBool('product.compact.a', true);
    await t.pumpWidget(host(c, const ProductFormScreen()));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'اسم المادة'), 'تجربة');
    await t.enterText(find.widgetWithText(TextField, 'الرصيد الافتتاحي'), '-1');
    await t.tap(find.text('حفظ المادة'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('راجع الأسعار'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('compact product entry keeps unsaved name between views', (
    t,
  ) async {
    size(t, 1200, 720);
    final c = await setup();
    await t.pumpWidget(host(c, const ProductFormScreen()));
    await t.pumpAndSettle();
    await t.tap(find.text('مضغوط'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'اسم المادة'), 'كتاب');
    expect(find.text('حفظ المادة').hitTestable(), findsOneWidget);
    expect(find.text('تحديد تاريخ الصلاحية').hitTestable(), findsOneWidget);
    await capture(t, 'item');
    await t.tap(find.text('العرض العادي'));
    await t.pumpAndSettle();
    expect(find.text('كتاب'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
