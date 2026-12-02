import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/services/local_db_service.dart';

void main() {
  test('Windows migration preserves invoices and queued writes across restarts', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final target = Directory('${root.path}/app/cashier_database');
    for (final name in ['sales', 'sync_queue']) {
      await File('${root.path}/$name.hive').writeAsBytes([1, 2, 3]);
    }
    await LocalDbService.prepareWindowsDatabase(root, target);
    final sales = File('${target.path}/sales.hive');
    expect(await sales.readAsBytes(), [1, 2, 3]);
    expect(await File('${target.path}/sync_queue.hive').readAsBytes(), [1, 2, 3]);
    await sales.writeAsBytes([4]);
    await LocalDbService.prepareWindowsDatabase(root, target);
    expect(await sales.readAsBytes(), [4]);
    expect(await File('${root.path}/sales.hive').readAsBytes(), [1, 2, 3]);
  });
  test('an unavailable legacy folder cannot publish an empty replacement database', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final inaccessible = Directory(root.path + "/unavailable-documents");
    final target = Directory('${root.path}/app/cashier_database');
    await expectLater(LocalDbService.prepareWindowsDatabase(inaccessible, target),
        throwsA(isA<FileSystemException>()));
    expect(await target.exists(), isFalse);
    expect(await target.parent.list().toList(), isEmpty);
  });
}
