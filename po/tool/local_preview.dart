import 'package:pos_app/features/settings/data/staff_repository.dart';
import 'package:pos_app/core/services/local_db_service.dart';
import 'package:pos_app/core/providers/tenant_provider.dart';
import 'package:pos_app/features/common/presentation/screens/dashboard_screen.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_models/shared_models.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class DevPaths extends PathProviderPlatform {
  final String path;
  DevPaths(this.path);
  @override
  Future<String> getApplicationDocumentsPath() async => path;
  @override
  Future<String> getApplicationSupportPath() async => path;
  @override
  Future<String> getTemporaryPath() async => path;
  @override
  Future<String> getApplicationCachePath() async => path;
  @override
  Future<String> getDownloadsPath() async => path;
}

class Offline extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Local development only');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isWindows || !const bool.fromEnvironment('GD_LOCAL_PREVIEW'))
    throw UnsupportedError('Windows preview only');
  HttpOverrides.global = Offline();
  final dir = await Directory(
    '${Platform.environment['LOCALAPPDATA']!}/GD-Art-Preview/pos_app',
  ).create(recursive: true);
  PathProviderPlatform.instance = DevPaths(dir.path);
  SharedPreferences.setMockInitialValues({
    'tenant_id': 'local_preview',
    'cars_license_verified': true,
  });
  final shop = TenantModel(
    id: 'local_preview',
    adminIds: [],
    name: 'تجربة محلية',
    createdAt: DateTime.now(),
    isActive: true,
    isPosEnabled: true,
    isCarsEnabled: true,
    posTier: 'A',
    carsTier: 'A',
    posDeviceLimit: 2,
    carsDeviceLimit: 2,
    posActivationCode: 'DEMO-POS',
    carsActivationCode: 'DEMO-CAR',
    posExpiryDate: DateTime.now().toUtc().add(const Duration(days: 30)),
    carsExpiryDate: DateTime.now().toUtc().add(const Duration(days: 30)),
  );
  await LocalDbService.init();
  await LocalDbService.getBox<TenantModel>('tenants').put(shop.id, shop);
  final prefs = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        staffListProvider(shop.id).overrideWith(
          (ref) async => [
            StaffMemberModel(
              id: 'staff_preview',
              tenantId: shop.id,
              name: 'مدير الاختبار',
              roleName: 'admin',
              createdAt: shop.createdAt,
            ),
          ],
        ),
        tenantProvider.overrideWith((ref) => Future<TenantModel?>.value(shop)),
      ],
      child: MaterialApp(
        title: 'DEV • pos_app',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar', 'IQ'),
        supportedLocales: const [Locale('ar', 'IQ'), Locale('en', 'US')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (ctx, child) => Column(
          children: [
            const Material(
              color: Color(0xff923700),
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: EdgeInsets.all(5),
                  child: Text(
                    'تطوير محلي   •   بيانات اختبار منفصلة   •   DEV',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: child!),
          ],
        ),
        home: const DashboardScreen(),
      ),
    ),
  );
}
