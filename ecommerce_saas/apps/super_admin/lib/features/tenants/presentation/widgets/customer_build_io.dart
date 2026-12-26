import 'dart:io';

Future<void> startCustomerBuild(String profile) async {
  final root = Platform.environment['GD_PROJECT_DIR'] ?? r'D:\my project - development';
  final script = File('$root/scripts/Build-CustomerStore.ps1');
  if (!await script.exists()) {
    throw StateError('Build-CustomerStore.ps1 • $root/scripts');
  }
  final result = await Process.run('powershell.exe', [
    '-NoProfile', '-Command',
    r"""$ErrorActionPreference='Stop'; Start-Process powershell.exe -ArgumentList ('-NoProfile -NoExit -STA -ExecutionPolicy RemoteSigned -File "' + $env:GD_BUILD_SCRIPT + '"')"""
  ], environment: {'GD_BUILD_SCRIPT': script.absolute.path, 'GD_BUILD_PROFILE': profile});
  if (result.exitCode != 0) throw StateError(result.stderr.toString());
}
