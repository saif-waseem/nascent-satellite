import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:super_admin/core/services/super_admin_firestore_service.dart';
import 'package:super_admin/features/shared/providers.dart';
import 'package:super_admin/features/tenants/presentation/widgets/subscription_dialog.dart';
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
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: CircularProgressIndicator())),
    ),
  );
  try {
    HttpOverrides.global = Offline();
    final dir = await Directory(
      '${Platform.environment['LOCALAPPDATA']!}/GD-Art-Preview/super',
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
    final db = FakeFirebaseFirestore();
    await db.collection('tenants').doc(shop.id).set(shop.toJson());
    final gateway = SandboxGateway();
    for (final m in ['pos', 'cars']) {
      gateway.data[m] = LicenseGateway.plan(shop, m);
    }
    final service = SuperAdminFirestoreService(db, gateway);
    runApp(
      ProviderScope(
        overrides: [
          superAdminFirestoreServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          title: 'DEV • super',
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
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    final current = await service.readTenantForLicensing(
                      shop.id,
                    );
                    if (ctx.mounted)
                      await showDialog<void>(
                        context: ctx,
                        builder: (_) =>
                            SubscriptionDialog(tenant: current, lang: 'ar'),
                      );
                  },
                  child: const Text(
                    'اختبار الاشتراكات • إعادة الضبط عند الإغلاق',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  } catch (e, st) {
    runApp(MaterialApp(home: Scaffold(body: SelectableText('$e\n$st'))));
  }
}

class SandboxGateway extends LicenseGateway {
  final data = <String, PlanStatus>{};
  @override
  Future<PlanStatus> status(String id, String m) async => data[m]!;
  @override
  Future<void> send(String id, String m, PlanStatus p) async {
    data[m] = {...p, 'pending': false};
  }
}
