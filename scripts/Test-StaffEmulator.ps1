param(
  [string]$WorkDirectory = (Join-Path ([IO.Path]::GetTempPath()) 'gd-staff-emulator'),
  [switch]$WithCashier,
  [switch]$WithOrders,
  [switch]$WithIsolation,
  [string]$FirebaseCli
)
$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot
New-Item -ItemType Directory -Path $WorkDirectory -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $source 'supabase/functions/pos-staff/service.ts'),(Join-Path $source 'ecommerce_saas/firestore.rules'),(Join-Path $PSScriptRoot 'staff-emulator.test.mjs'),(Join-Path $PSScriptRoot 'attendance-pg.test.mjs'),(Join-Path $source 'docs/ATTENDANCE.sql'),(Join-Path $source 'docs/DEVICE_SEATS.sql'),(Join-Path $source 'docs/TIER_TRANSFER.sql') -Destination $WorkDirectory -Force
$prior=$env:GD_POS_TEST_DIRECTORY
Push-Location $WorkDirectory
try {
  $env:GD_POS_TEST_DIRECTORY=$null
  if ($WithCashier) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'cashier-loopback.mjs') -Destination $WorkDirectory -Force
    $env:GD_POS_TEST_DIRECTORY=Join-Path $source 'po'
  }
  if (($WithCashier -and !(Test-Path 'node_modules/ws')) -or !(Test-Path 'node_modules/@firebase/rules-unit-testing') -or !(Test-Path 'node_modules/@electric-sql/pglite')) {
    npm.cmd install --ignore-scripts --no-audit --no-fund @firebase/rules-unit-testing@5.0.2 firebase@12.19.0 @electric-sql/pglite@0.3.14 ws@8.23.0
    if ($LASTEXITCODE) {throw 'Test dependencies unavailable'}
  }
  Set-Content -LiteralPath firebase.json -Value '{"emulators":{"firestore":{"host":"127.0.0.1","port":18786},"ui":{"enabled":false}},"firestore":{"rules":"firestore.rules"}}' -Encoding utf8
  $tests = 'node --test --test-concurrency=1 staff-emulator.test.mjs'
  if ($WithOrders) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'order-alerts.test.mjs') -Destination $WorkDirectory -Force
    $tests += ' order-alerts.test.mjs'
  }
  if ($WithIsolation) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'firestore-isolation.test.mjs') -Destination $WorkDirectory -Force
    $tests += ' firestore-isolation.test.mjs'
  }
  $parameters = @('emulators:exec','--only','firestore','--project','demo-gd-pos',$tests)
  if ($FirebaseCli) { node $FirebaseCli @parameters }
  else { npx.cmd --yes firebase-tools@15.37.0 @parameters }
  if ($LASTEXITCODE) {throw 'Staff emulator tests failed'}
} finally {
  $env:GD_POS_TEST_DIRECTORY=$prior
  Pop-Location
}
