#requires -Version 7
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ServerFile,
    [Parameter(Mandatory)][ValidateSet('pos','cars')][string]$Module,
    [Parameter(Mandatory)][string]$MasterEmail,
    [Parameter(Mandatory)][string]$RecoveryKeyFile,
    [string]$Url='https://axcdhxubqzbzjpbhyvvf.supabase.co',
    [string]$PublishableKey='sb_publishable_wVnAoc2K3TewY6Wpb0-D4Q_fX94VBMH'
)
$ErrorActionPreference='Stop'
$ServerFile=(Resolve-Path -LiteralPath $ServerFile).Path
$folder=Split-Path $ServerFile
$lock=[IO.File]::Open((Join-Path $folder '.setup-lock'),'OpenOrCreate','ReadWrite','None')
try {
    $server=Get-Content -LiteralPath $ServerFile -Raw | ConvertFrom-Json -AsHashtable
    $path=Join-Path $folder 'monthly-private.json'
    $config=if(Test-Path -LiteralPath $path){Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable}else{@{}}
    $key=(Get-Content -LiteralPath $RecoveryKeyFile -Raw).Trim()
    if($key -notmatch '^[0-9a-fA-F]{64}$'){throw 'Invalid recovery key. Use a 32-byte hex key.'}
    if($config.ContainsKey($Module) -and $config[$Module].recoveryKey -ne $key){throw 'Existing recovery key differs.'}
    $password=Read-Host -Prompt 'Dedicated Supabase master account password' -AsSecureString
    $config[$Module]=@{url=$Url;publishableKey=$PublishableKey;email=$MasterEmail;password=[Net.NetworkCredential]::new('',$password).Password;recoveryKey=$key}
    $temp=Join-Path $folder ([guid]::NewGuid().ToString()+'.tmp')
    [IO.File]::WriteAllText($temp,'')
    $acl=Get-Acl -LiteralPath $temp
    $acl.SetAccessRuleProtection($true,$false)
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.WindowsIdentity]::GetCurrent().User,'FullControl','Allow'))
    Set-Acl -LiteralPath $temp -AclObject $acl
    [IO.File]::WriteAllText($temp,($config | ConvertTo-Json -Depth 6))
    [IO.File]::Move($temp,$path,$true)
    $server.monthlyFile=$path
    [IO.File]::WriteAllText("$ServerFile.new",($server | ConvertTo-Json -Depth 6))
    [IO.File]::Move("$ServerFile.new",$ServerFile,$true)
    Write-Host 'Restart the LAN master under this Windows account after setup.'
} finally {$lock.Dispose()}
