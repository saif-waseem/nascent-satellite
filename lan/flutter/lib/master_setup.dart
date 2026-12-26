import 'dart:io';
import 'dart:async';

final _windows = <String, Process>{};

bool masterConfigured(String tenant) =>
    Platform.isWindows &&
    RegExp(r'^[A-Za-z0-9_-]+(?: [A-Za-z0-9_-]+)*$').hasMatch(tenant) &&
    File(
      '${Platform.environment['LOCALAPPDATA']}/GD ART/LAN/$tenant/server.json',
    ).existsSync();

Future<String> openMasterSetup(String tenant, String module) async {
  if (!Platform.isWindows ||
      !RegExp(r'^[A-Za-z0-9_-]+(?: [A-Za-z0-9_-]+)*$').hasMatch(tenant) ||
      !['pos', 'cars'].contains(module)) {
    throw StateError('تحقق من معرّف المتجر ومن استخدام حاسبة Windows الرئيسية');
  }
  final root = File(Platform.resolvedExecutable).parent.path + '/master';
  for (final name in [
    'Manage.ps1',
    'New-Pairing.ps1',
    'server.mjs',
    'transfer.mjs',
    'node.exe',
  ]) {
    if (!File('$root/$name').existsSync())
      throw StateError('ملف $name مفقود. فك ضغط الحزمة كاملة مع مجلد master');
  }
  final shell = File(
    '${Platform.environment['SystemRoot']}/System32/WindowsPowerShell/v1.0/powershell.exe',
  );
  if (!shell.existsSync())
    throw StateError('لم يعثر البرنامج على Windows PowerShell');
  final key = '$module/$tenant';
  if (_windows.containsKey(key))
    return 'نافذة إدارة الأجهزة مفتوحة. يمكنك متابعة المعاينة بعد تشغيل الرئيسي.';
  final process = await Process.start(shell.path, [
    '-NoProfile',
    '-STA',
    '-WindowStyle',
    'Hidden',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    '$root/Manage.ps1',
    '-Tenant',
    tenant,
    '-Module',
    module,
  ]);
  _windows[key] = process;
  unawaited(process.stdout.drain<void>());
  unawaited(process.stderr.drain<void>());
  unawaited(process.stdin.close());
  final exit = process.exitCode.whenComplete(() {
    _windows.remove(key);
  });
  final status = await Future.any<int?>([
    exit,
    Future<int?>.delayed(const Duration(milliseconds: 800), () => null),
  ]);
  if (status != null && status != 0)
    throw StateError('تعذّر فتح إدارة الأجهزة ($status)');
  return 'شغّل الرئيسي في نافذة إدارة الأجهزة ثم ارجع إلى الكاشير. يمكنك المتابعة دون انتظار إغلاق النافذة.';
}
