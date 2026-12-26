#requires -Version 7
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ServerFile,[ValidateSet('pos','cars')][string]$Module='pos')
$ErrorActionPreference='Stop'
$cli=Join-Path $PSScriptRoot 'backup-cli.mjs'
while ($true) {
    Write-Host '1. آخر نسخة وموعد النسخة القادمة'
    Write-Host '2. استعراض النسخ واسترجاع نسخة'
    Write-Host '3. خروج'
    switch (Read-Host 'اختر رقماً') {
        '1' {node $cli $ServerFile $Module status}
        '2' {
            $items=node $cli $ServerFile $Module list-json
            if ($LASTEXITCODE -ne 0) {Write-Warning 'تعذر تحميل قائمة النسخ.';break}
            $copies=@(ConvertFrom-Json -InputObject $items -NoEnumerate)[0]
            if (!$copies.Count) {Write-Host 'لا توجد نسخة متاحة.';break}
            for ($i=0;$i -lt $copies.Count;$i++) {
                $time=[DateTimeOffset]::FromUnixTimeMilliseconds([long]$copies[$i].Substring(0,13)).LocalDateTime
                Write-Host ("{0}. {1}" -f ($i+1),$time)
            }
            $number=0
            if(![int]::TryParse((Read-Host 'رقم النسخة أو 0 للعودة'),[ref]$number) -or $number -lt 1 -or $number -gt $copies.Count){break}
            Write-Host 'سيستبدل البرنامج بيانات هذا التطبيق على الرئيسي ويحفظ نسخة محلية من وضعه الحالي.'
            if((Read-Host 'اكتب استرجاع للتأكيد') -ceq 'استرجاع'){node $cli $ServerFile $Module restore $copies[$number-1] --confirm}
        }
        '3' {return}
    }
}
