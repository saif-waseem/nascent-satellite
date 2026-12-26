# تشغيل النسخة الشهرية للجهاز الرئيسي

تخص هذه الباقة الكاشير وعقود السيارات. لكل متجر وتطبيق حساب نسخ مستقل ومفتاح استرجاع مستقل. يقرأ الرئيسي قاعدة SQLite التي اعتمدت عمليات الأجهزة الفرعية. الصور المرتبطة برابط أو بملف خارجي لا تُنسخ محتوياتها ضمن قاعدة البيانات. تبقى المسودات غير المعتمدة على الجهاز الذي أنشأها.

## إعداد الاشتراك

1. على مشروع Supabase طبّق DEVICE_SEATS.sql ثم MONTHLY_MASTER.sql وانشر نسخة device-license الجديدة. من سوبر أدمن اختر الباقة C الجديدة وحد الأجهزة، ثم انشر إعداد الاشتراك.
2. في Supabase Authentication أنشئ مستخدماً مؤكداً مخصصاً للجهاز الرئيسي. اربط UUID الخاص به بالاشتراك من SQL Editor باستخدام قيم المتجر الفعلية. استخدم pos للكاشير وcars للعقود.

```sql
insert into license_private.backup_principals(uid,tenant,module)
values ('<UUID>'::uuid,'<tenant>','pos');
```

3. احفظ مفتاح الاسترجاع في مكان خاص مستقل عن الحاسبة. لتوليد مفتاح **جديد لأول إعداد فقط** شغّل PowerShell 7 على وسيط استرجاع خاص. يفشل الأمر إذا كان الملف موجوداً.

```powershell
$keyFile = [IO.File]::Open('E:\pos-recovery.key','CreateNew','Write','None')
try {
    $key = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
    $keyFile.Write([Text.Encoding]::ASCII.GetBytes($key))
} finally { $keyFile.Dispose() }
```

4. بعد إعداد الشبكة بأداة New-Pairing، شغّل الأوامر التالية من مجلد التطوير بحساب Windows الذي يشغّل الرئيسي. بدّل اسم المتجر والبريد والمسار. احتفظ أيضاً بنسخة آمنة من إعدادات اقتران الرئيسي وشهادته ومفتاح TLS إذا أردت أن تعود الأجهزة للاتصال بعنوانه القديم.

```powershell
$server = "$env:LOCALAPPDATA/GD ART/LAN/SHOP/server.json"
./lan/Set-MonthlyBackup.ps1 -ServerFile $server -Module pos -MasterEmail 'master@example.com' -RecoveryKeyFile 'E:\pos-recovery.key'
node lan/server.mjs $server
```

تبقى بيانات دخول النسخ على الرئيسي. اترك خدمته تعمل لتنفذ الجدولة. يبدأ بأول نسخة عند التشغيل، ويتحقق من مطابقـة الملف بعد تنزيله ثم يحدد الموعد بعد شهر تقويمي. إذا تعذر الرفع، يحتفظ بالموعد المستحق ويعيد المحاولة كل 15 دقيقة أثناء التشغيل. بعد إطفاء الحاسبة يستدرك الموعد عند التشغيل التالي. تظهر التواريخ للأجهزة المقترنة. يفرض Supabase حد حجم الملف حسب إعدادات المشروع ومساحة الخطة، ويظهر فشل الطلب في سجل الرئيسي.

## استرجاع نسخة

على Windows يمكنك تشغيل القائمة العربية لاختيار النسخة حسب تاريخها وتأكيد استرجاعها.

```powershell
./lan/Manage-MonthlyBackup.ps1 -ServerFile $server -Module pos
```

لاستخدام سطر الأوامر من الجهاز الرئيسي شغّل الأمر الأول لعرض النسخ واختر المعرّف حسب التاريخ. أوقف إدخال المبيعات لحين مراجعة الرصيد بعد الاسترجاع. يؤكّد الخيار الأخير استبدال بيانات التطبيق المحدد.

```powershell
node lan/backup-cli.mjs $server pos list
node lan/backup-cli.mjs $server pos restore BACKUP_ID --confirm
node lan/backup-cli.mjs $server pos status
```

يحفظ البرنامج نسخة محلية مشفرة قبل الاستبدال ويطبع مسارها. للرجوع إليها شغّل الأمر التالي.

```powershell
node lan/backup-cli.mjs $server pos restore-local 'PATH_TO_SAFETY_FILE' --confirm
```

على جهاز بديل استخدم نفس معرّف المتجر وحساب النسخ ومفتاح الاسترجاع. جهّز إعدادات الرئيسي ثم استرجع النسخة قبل إطلاق خادم الشبكة. إذا أردت إعادة استخدام ملفات اقتران الأجهزة فاستعد شهادة الرئيسي ومفتاحها وإعدادات الأجهزة وعنوان الشبكة أيضاً. يعمل تنزيل النسخ عند توفر اتصال واشتراك شهري فعّال.
