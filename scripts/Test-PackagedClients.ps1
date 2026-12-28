# Point only at a trusted local QA build with the original Records/SHA256.txt.
param([Parameter(Mandatory)][string]$Directory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $Directory).Path
$manifest=Join-Path $root 'Records/SHA256.txt'
$expected=@{}
foreach($line in Get-Content -LiteralPath $manifest){
    if($line -notmatch '^([0-9A-F]{64}) (.+)$'){throw 'Invalid package manifest'}
    $key=$Matches[2]
    if($expected.ContainsKey($key)){throw "Duplicate manifest entry $key"}
    $expected[$key]=$Matches[1]
}
foreach($area in 'Android','Windows'){
    foreach($file in Get-ChildItem -LiteralPath (Join-Path $root $area) -File -Recurse){
        $key=$file.FullName.Substring($root.Length+1)
        if(!$expected.ContainsKey($key) -and $file.DirectoryName -eq (Join-Path $root $area) -and $file.Extension -eq '.zip'){
            Write-Output "Separate user archive outside original build: $key"
            continue
        }
        if($expected[$key] -ne (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash){throw "Changed or extra file $key"}
        $expected.Remove($key)
    }
}
if($expected.Count){throw 'Missing package files'}
Write-Output 'Package manifest OK'
foreach($app in 'Cashier','Cars'){
    $master=Join-Path $root "Windows/$app/master"
    foreach($file in 'server.mjs','store.mjs','transfer.mjs','monthly.mjs','pairing.mjs','New-Pairing.ps1'){
        $source=Join-Path $PSScriptRoot "../lan/$file"
        if((Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath (Join-Path $master $file)).Hash){throw "$app module differs from source: $file"}
    }
    Write-Output "Testing $app"
    & (Join-Path $master 'node.exe') --no-warnings (Join-Path $PSScriptRoot 'packaged-lan.mjs') $master
    if($LASTEXITCODE){throw "$app LAN tests failed"}
}
