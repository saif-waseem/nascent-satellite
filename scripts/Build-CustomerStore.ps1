[CmdletBinding()]
param(
    [string]$Profile,
    [string]$Icon,
    [string]$FirebaseConfig,
    [string]$SigningKey,
    [string]$SigningAlias,
    [int]$VersionCode,
    [string]$OutputDirectory,
    [switch]$NoOpen,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
function Pick-File($title, $filter) {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $dialog.Title = $title
        $dialog.Filter = $filter
        if ($dialog.ShowDialog() -ne 'OK') { throw 'Cancelled' }
        return $dialog.FileName
    } finally { $dialog.Dispose() }
}
function Copy-Source($source, $target) {
    & robocopy $source $target /E /XJ /NFL /NDL /NJH /NJS /NP /XD build .gradle .kotlin .dart_tool ephemeral .cxx /XF local.properties | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Cannot copy $source" }
}
if (!$Profile) {
    $Profile = if ($env:GD_BUILD_PROFILE) { $env:GD_BUILD_PROFILE } else { Get-Clipboard -Raw }
}
$store = $Profile | ConvertFrom-Json
$id = [string]$store.tenantId
$name = [string]$store.name
if ($id -notmatch '^[^/\\\x00-\x1F]{1,128}$' -or $id -ceq 'auto' -or [string]::IsNullOrWhiteSpace($name)) {
    throw 'Copy the store release profile from Super Admin first.'
}
$prefix = 'com.saas.ecommerce.user_app'
if ($id -cmatch '^[a-z][a-z0-9_]*$') { $package = "$prefix.$id" }
else {
    $hex = [BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($id)).Replace('-','').ToLowerInvariant()
    $package = "$prefix.tenant.t$hex"
}
$root = Split-Path $PSScriptRoot
$source = Join-Path $root 'ua'
Write-Host "$name ($id)  Android: $package"
if (!$FirebaseConfig) { $FirebaseConfig = Join-Path $source 'android/app/google-services.json' }
function Test-Registration($path) {
    $config = Get-Content -LiteralPath $path -Encoding UTF8 -Raw | ConvertFrom-Json
    return ($config.project_info.project_id -ceq 'my-store-b0723' -and $config.client.client_info.android_client_info.package_name -ccontains $package)
}
if (!(Test-Registration $FirebaseConfig)) {
    if ($CheckOnly) { throw "Register $package in Firebase project my-store-b0723" }
    Write-Host "Firebase Console > Project settings > Add app > Android: $package. Download google-services.json."
    $FirebaseConfig = Pick-File "Firebase configuration for $package" 'Firebase configuration|*.json'
    if (!(Test-Registration $FirebaseConfig)) { throw "Firebase configuration does not match $package and my-store-b0723" }
}
if (!$Icon) { $Icon = Pick-File "Launcher icon - $name" 'PNG or JPEG|*.png;*.jpg;*.jpeg' }
$image = [Drawing.Image]::FromFile((Resolve-Path -LiteralPath $Icon).Path)
try {
    if ($image.Width -ne $image.Height) { throw 'Choose a square icon.' }
} finally { $image.Dispose() }
if ($CheckOnly) { Write-Output "Verified store, package, Firebase registration and icon: $package"; return }

$versionText = if ($VersionCode) { $VersionCode } else { Read-Host 'Android version code (higher than the last published version; Enter to use current Unix time)' }
$version = if ($versionText) { [int]$versionText } else { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
if ($version -le 0 -or $version -gt 2100000000) { throw 'Invalid Android version code' }
Write-Host 'Choose the Android signing keystore. For updates use the same key as the installed app.'
$key = if ($SigningKey) { (Resolve-Path -LiteralPath $SigningKey).Path } else { Pick-File 'Android signing keystore' 'Signing keys|*.jks;*.keystore;*.p12;*.pfx|All files|*.*' }
$alias = if ($SigningAlias) { $SigningAlias } else { Read-Host 'Signing key alias' }
if (!$alias.Trim()) { throw 'Signing key alias is required' }
$storePassword = if ($env:GD_STORE_KEY_PASSWORD) { ConvertTo-SecureString $env:GD_STORE_KEY_PASSWORD -AsPlainText -Force } else { Read-Host 'Keystore password' -AsSecureString }
$entryPassword = if ($env:GD_STORE_ENTRY_PASSWORD) { ConvertTo-SecureString $env:GD_STORE_ENTRY_PASSWORD -AsPlainText -Force } else { Read-Host 'Key password (Enter if same)' -AsSecureString }
$releaseDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) "GD ART Releases/$package"
if ($OutputDirectory) { $releaseDir = $OutputDirectory }
[IO.Directory]::CreateDirectory($releaseDir) | Out-Null
$result = Join-Path $releaseDir "$package-$version.apk"
if (Test-Path -LiteralPath $result) { throw "Version already exists: $result" }
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$stage = Join-Path $tempRoot ("gd-store-" + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($stage) | Out-Null
try {
    $app = Join-Path $stage 'ua'
    Copy-Source (Join-Path $root 'gd_health') (Join-Path $stage 'gd_health')
    Copy-Source (Join-Path $root 'pa/shared_models') (Join-Path $stage 'pa/shared_models')
    Copy-Source (Join-Path $root 'pa/shared_ui') (Join-Path $stage 'pa/shared_ui')
    foreach ($dir in 'android','lib','assets') { Copy-Source (Join-Path $source $dir) (Join-Path $app $dir) }
    foreach ($file in 'pubspec.yaml','pubspec.lock','.metadata') { Copy-Item -LiteralPath (Join-Path $source $file) -Destination $app }
    Copy-Item -LiteralPath $FirebaseConfig -Destination (Join-Path $app 'android/app/google-services.json') -Force
    $res = Join-Path $app 'android/app/src/main/res'
    $xmlPath = Join-Path $res 'values/strings.xml'
    [xml]$strings = Get-Content -LiteralPath $xmlPath -Raw -Encoding UTF8
    $node = $strings.SelectSingleNode('/resources/string[@name="app_name"]')
    $node.InnerText = '"' + $name.Replace('\','\\').Replace('"','\"').Replace("'", "\'") + '"'
    $node.SetAttribute('formatted','false')
    $strings.Save($xmlPath)
    $image = [Drawing.Image]::FromFile((Resolve-Path -LiteralPath $Icon).Path)
    try {
        $sizes = @{mdpi=48;hdpi=72;xhdpi=96;xxhdpi=144;xxxhdpi=192}
        foreach ($density in $sizes.Keys) {
            $size = $sizes[$density]
            $bitmap = New-Object Drawing.Bitmap($size,$size)
            $graphics = [Drawing.Graphics]::FromImage($bitmap)
            try {
                $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $graphics.DrawImage($image,0,0,$size,$size)
                $bitmap.Save((Join-Path $res "mipmap-$density/launcher_icon.png"),[Drawing.Imaging.ImageFormat]::Png)
            } finally { $graphics.Dispose(); $bitmap.Dispose() }
        }
    } finally { $image.Dispose() }
    $defines = @{ STORE_ID=$id; STORE_NAME=$name; STORE_PACKAGE=$package }
    foreach ($var in 'FACEBOOK_APP_ID','FACEBOOK_CLIENT_TOKEN','GOOGLE_WEB_CLIENT_ID') {
        $value = [Environment]::GetEnvironmentVariable($var)
        if ($value) { $defines[$var]=$value }
    }
    $defineFile = Join-Path $stage 'store.json'
    [IO.File]::WriteAllText($defineFile,($defines | ConvertTo-Json -Compress))
    Push-Location $app
    try {
        $env:GD_STORE_KEY_FILE = $key
        $env:GD_STORE_KEY_ALIAS = $alias
        $env:GD_STORE_KEY_PASSWORD = [Net.NetworkCredential]::new('', $storePassword).Password
        $env:GD_STORE_ENTRY_PASSWORD = if ($entryPassword.Length) { [Net.NetworkCredential]::new('', $entryPassword).Password } else { $env:GD_STORE_KEY_PASSWORD }
        & flutter build apk --release --no-tree-shake-icons "--build-number=$version" "--dart-define-from-file=$defineFile"
        if ($LASTEXITCODE) { throw 'Android build failed' }
        [IO.File]::Copy((Join-Path $app 'build/app/outputs/flutter-apk/app-release.apk'), $result, $false)
        Write-Host "APK: $result"
        if (!$NoOpen) { Invoke-Item -LiteralPath $releaseDir }
    } finally {
        foreach ($var in 'GD_STORE_KEY_FILE','GD_STORE_KEY_ALIAS','GD_STORE_KEY_PASSWORD','GD_STORE_ENTRY_PASSWORD') { [Environment]::SetEnvironmentVariable($var,$null,'Process') }
        Pop-Location
    }
} finally {
    $verified = (Resolve-Path -LiteralPath $stage).Path
    if ([IO.Path]::GetDirectoryName($verified).TrimEnd('\') -eq $tempRoot.TrimEnd('\') -and [IO.Path]::GetFileName($verified) -match '^gd-store-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $verified -Recurse -Force
    }
}
