# Run from a clean checkout. Does not launch installed apps or deploy services.
param([switch]$Offline)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$failed = @()
Push-Location $root
try {
    node --test lan/monthly.test.mjs lan/pairing.test.mjs lan/store.test.mjs lan/transfer.test.mjs
    if ($LASTEXITCODE) { $failed += 'lan' }
    foreach ($app in 'po','st','ua','ecommerce_saas/apps/super_admin','ecommerce_saas/apps/cars_app','pa/shared_models') {
        Write-Output "== $app =="
        Set-Location (Join-Path $root $app)
        $options = @()
        if ($Offline) { $options += '--offline' }
        if (Test-Path pubspec.lock) { $options += '--enforce-lockfile' }
        flutter pub get @options
        if ($LASTEXITCODE) { $failed += "$app dependencies"; continue }
        $testOptions = @()
        if ($app -eq 'po') {
            $testOptions += '--dart-define=SUPABASE_URL=http://127.0.0.1:38972'
        }
        if ($app -eq 'ecommerce_saas/apps/super_admin') {
            $testOptions += '--dart-define=SUPABASE_URL=http://127.0.0.1:38971'
        }
        flutter test --no-pub -r expanded @testOptions
        if ($LASTEXITCODE) { $failed += "$app tests" }
    }
} finally { Pop-Location }
if ($failed.Count) { throw "Failed checks: $($failed -join ', ')" }
