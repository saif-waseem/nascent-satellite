param([Parameter(Mandatory)][string]$ReleaseDirectory)
$ErrorActionPreference = 'Stop'
$node = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
if ((& $node -v) -ne 'v24.20.0') { throw 'Use Node.js 24.20.0 for the Windows master package.' }
$lan = Join-Path (Split-Path $PSScriptRoot) 'lan'
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
if (!(Test-Path -LiteralPath (Join-Path $release 'data/app.so'))) { throw 'Missing Flutter Windows release' }
$target = Join-Path $release 'master'
if (Test-Path -LiteralPath $target) { throw 'Use a clean release directory without an existing master folder.' }
New-Item -Path $target -ItemType Directory | Out-Null
Copy-Item -LiteralPath $node -Destination $target
foreach ($name in 'Node-LICENSE.txt','Manage.ps1','Manage-MonthlyBackup.ps1','New-Pairing.ps1','Set-MonthlyBackup.ps1','backup-cli.mjs','monthly.mjs','pairing.mjs','server.mjs','store.mjs','transfer.mjs') {
    $source = Join-Path $lan $name
    if ($name.EndsWith('.mjs')) {
        & $node --check $source
        if ($LASTEXITCODE) { throw "Invalid module $name" }
    }
    Copy-Item -LiteralPath $source -Destination $target
}
