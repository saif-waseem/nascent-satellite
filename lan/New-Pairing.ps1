[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+(?: [A-Za-z0-9_-]+)*$')][string]$Tenant,
    [Parameter(Mandatory)][ipaddress]$Address,
    [ValidateRange(1,65535)][int]$Port = 8743,
    [ValidateSet('pos','cars')][string]$Module = 'pos',
    [string]$Directory = (Join-Path $env:LOCALAPPDATA 'GD ART/LAN')
)
$ErrorActionPreference = 'Stop'
$root = Join-Path $Directory $Tenant
[IO.Directory]::CreateDirectory($root) | Out-Null
$path = Join-Path $root 'server.json'
$lock = [IO.File]::Open((Join-Path $root '.setup-lock'), 'OpenOrCreate','ReadWrite','None')
try {
    if (Test-Path -LiteralPath $path) {
        $config = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ($config.address -ne $Address.ToString() -or $config.port -ne $Port) {throw 'Use the original LAN address and port for this installation.'}
    } else {
        $rsa = if($PSVersionTable.PSVersion.Major -lt 7){[Security.Cryptography.RSACng]::new(3072)}else{[Security.Cryptography.RSA]::Create(3072)}
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=GD ART LAN $Tenant",$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $names = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
        $names.AddIpAddress($Address)
        $request.CertificateExtensions.Add($names.Build())
        $cert = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-5),[DateTimeOffset]::UtcNow.AddYears(5))
        $config = @{tenant=$Tenant;address=$Address.ToString();port=$Port;devices=@();database=(Join-Path $root 'business.sqlite');key=(Join-Path $root 'key.pem');cert=(Join-Path $root 'cert.pem')}
        if($PSVersionTable.PSVersion.Major -lt 7){
          $keyBytes=$rsa.Key.Export([Security.Cryptography.CngKeyBlobFormat]::Pkcs8PrivateBlob)
          [IO.File]::WriteAllText($config.key,("-----BEGIN PRIVATE KEY-----"+[Environment]::NewLine+[Convert]::ToBase64String($keyBytes,'InsertLineBreaks')+[Environment]::NewLine+"-----END PRIVATE KEY-----"))
          [IO.File]::WriteAllText($config.cert,("-----BEGIN CERTIFICATE-----"+[Environment]::NewLine+[Convert]::ToBase64String($cert.RawData,'InsertLineBreaks')+[Environment]::NewLine+"-----END CERTIFICATE-----"))
        }else{
        [IO.File]::WriteAllText($config.key,$rsa.ExportPkcs8PrivateKeyPem())
        [IO.File]::WriteAllText($config.cert,$cert.ExportCertificatePem())
        }
        $rsa.Dispose()
        $cert.Dispose()
    }
    $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    $sha=[Security.Cryptography.SHA256]::Create()
    try{
      $bytes=New-Object byte[] 32
      $rng.GetBytes($bytes)
      $token=[BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
      $digest=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($token))).Replace('-','').ToLowerInvariant()
    }finally{$rng.Dispose();$sha.Dispose()}
    $config.devices = @($config.devices) + @{module=$Module;digest=$digest}
    $tempPath = "$path.new"
    [IO.File]::WriteAllText($tempPath,($config | ConvertTo-Json -Depth 4))
    if([IO.File]::Exists($path)){[IO.File]::Replace($tempPath,$path,[System.Management.Automation.Language.NullString]::Value)}else{[IO.File]::Move($tempPath,$path)}
    $profile = @{tenant=$Tenant;module=$Module;url=("https://"+$Address+":"+$Port);token=$token;certificate=[IO.File]::ReadAllText($config.cert)}
    $profilePath = Join-Path $root ("pair-"+$Module+"-"+$digest.Substring(0,10)+".json")
    [IO.File]::WriteAllText($profilePath,($profile | ConvertTo-Json))
    Write-Output $profilePath
} finally { $lock.Dispose() }
