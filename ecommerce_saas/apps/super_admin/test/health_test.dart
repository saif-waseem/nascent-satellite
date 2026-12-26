import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_health/gd_health.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Local diagnostics retain only the last category, time and build, and throttle duplicates',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      Health.install('pos', 203, online: false);
      Health.record('sync');
      await Future<void>.delayed(Duration.zero);
      final raw = prefs.getString('gd.lastFault')!;
      final data = jsonDecode(raw) as Map;
      expect(data.keys, unorderedEquals(['category', 'time', 'build']));
      expect(data['category'], 'sync');
      expect(data['build'], 203);
      Health.record('sync');
      await Future<void>.delayed(Duration.zero);
      expect(prefs.getString('gd.lastFault'), raw);
      Health.record('license');
      await Future<void>.delayed(Duration.zero);
      expect(
        jsonDecode(prefs.getString('gd.lastFault')!)['category'],
        'license',
      );
    },
  );
}
