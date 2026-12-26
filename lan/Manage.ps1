#requires -Version 5.1
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+(?: [A-Za-z0-9_-]+)*$')][string]$Tenant,
      [Parameter(Mandatory)][ValidateSet('pos','cars')][string]$Module)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$root=Join-Path $env:LOCALAPPDATA "GD ART/LAN/$Tenant"
$config=Join-Path $root 'server.json'
$node=Join-Path $PSScriptRoot 'node.exe'
if(!(Test-Path -LiteralPath $node)){$node=(Get-Command node -ErrorAction Stop).Source}
$form=[Windows.Forms.Form]::new()
$form.Text="إدارة الأجهزة · $Tenant"
$form.RightToLeft='Yes'
$form.RightToLeftLayout=$true
$form.Size=[Drawing.Size]::new(620,650)
$form.Add_Shown({$form.TopMost=$true;$form.Activate();$form.TopMost=$false})
$form.StartPosition='CenterScreen'
$form.Font=[Drawing.Font]::new('Segoe UI',12)
$panel=[Windows.Forms.FlowLayoutPanel]::new()
$panel.Dock='Fill'
$panel.FlowDirection='TopDown'
$panel.WrapContents=$false
$panel.AutoScroll=$true
$panel.Padding=[Windows.Forms.Padding]::new(18)
$form.Controls.Add($panel)
function New-LanControl($type,$caption,$height){
    $c=New-Object "Windows.Forms.$type"
    $c.Text=$caption
    $c.Size=[Drawing.Size]::new(536,$height)
    $panel.Controls.Add($c)
    return $c
}
$title=New-LanControl Label "الحاسبة الرئيسية · $env:COMPUTERNAME" 35
$hint=New-LanControl Label 'عنوان هذه الحاسبة على شبكة المحل' 28
$ip=New-LanControl ComboBox '' 36
$ips=@([Net.Dns]::GetHostAddresses([Net.Dns]::GetHostName())|Where-Object AddressFamily -eq InterNetwork|ForEach-Object IPAddressToString)
foreach($addr in $ips){[void]$ip.Items.Add($addr)}
if($ips.Count){$ip.SelectedIndex=0}
if(Test-Path -LiteralPath $config){$ip.Text=(Get-Content $config -Raw|ConvertFrom-Json).address;$ip.Enabled=$false}
$start=New-LanControl Button 'تشغيل الرئيسي على هذا العنوان' 43
$issue=New-LanControl Button 'إضافة جهاز فرعي · إصدار رمز لخمس دقائق' 43
$details=New-LanControl TextBox '' 90
$details.Multiline=$true
$details.ReadOnly=$true
$details.RightToLeft='No'
$listLabel=New-LanControl Label 'الأجهزة المقترنة بالرمز' 29
$list=New-LanControl ListBox '' 120
$refresh=New-LanControl Button 'تحديث حالة الأجهزة' 38
$msg=New-LanControl Label '' 65
function Get-LanInfo($action){
    $out=& $node (Join-Path $PSScriptRoot 'pairing.mjs') $config $Module $action
    if($LASTEXITCODE -ne 0){throw 'تعذر قراءة قاعدة الرئيسي'}
    $out | ConvertFrom-Json
}
function Update-LanList{
    $info=Get-LanInfo 'list'
    $list.Items.Clear()
    foreach($d in $info.devices){
      $age=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()-$d.seen
      $state=if($age -lt 15000){'متصل'}else{'آخر اتصال '+[DateTimeOffset]::FromUnixTimeMilliseconds($d.seen).LocalDateTime}
      [void]$list.Items.Add("$($d.name) · $state")
    }
}
$start.Add_Click({
  try{
    if(!(Test-Path $config)){
      $address=[ipaddress]::Parse($ip.Text.Trim())
      if($address.IPAddressToString -notin $ips){throw 'اختر عنواناً تابعاً لهذه الحاسبة'}
      $null=& (Join-Path $PSScriptRoot 'New-Pairing.ps1') -Tenant $Tenant -Address $address -Module $Module
      $ip.Enabled=$false
    }
    $cfg=Get-Content $config -Raw|ConvertFrom-Json
    $open=Get-NetTCPConnection -LocalPort $cfg.port -State Listen -ErrorAction SilentlyContinue | Where-Object LocalAddress -eq $cfg.address
    if(!$open){
      $args=@('"'+(Join-Path $PSScriptRoot 'server.mjs')+'"','"'+$config+'"')
      $proc=Start-Process -FilePath $node -ArgumentList ($args -join ' ') -WindowStyle Hidden -PassThru
      Start-Sleep -Milliseconds 900
      if($proc.HasExited){throw 'تعذر تشغيل الخدمة. تحقق من عنوان الشبكة والمنفذ.'}
    }
    $msg.Text='الرئيسي جاهز. أغلق النافذة لمتابعة النقل، ثم أصدر رمزاً لكل جهاز.'
    Update-LanList
  }catch{$msg.Text=$_.Exception.Message}
})
$issue.Add_Click({
  try{
    if(!(Test-Path $config)){throw 'شغّل الرئيسي أولاً'}
    $info=Get-LanInfo 'issue'
    $details.Text="رمز الربط     $($info.pin)`r`nعنوان الرئيسي     $($info.address)`r`nبصمة الرئيسي     $($info.fingerprint)"
    $msg.Text='اكتب الرمز على الجهاز الفرعي وطابق البصمة. ينتهي الرمز بعد استخدامه أو بعد خمس دقائق.'
    Update-LanList
  }catch{$msg.Text=$_.Exception.Message}
})
$refresh.Add_Click({try{Update-LanList}catch{$msg.Text=$_.Exception.Message}})
[void]$form.ShowDialog()
