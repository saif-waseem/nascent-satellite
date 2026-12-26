# GD ART

**المرحلة الحالية هي إصلاح الأعطال على [fixes](https://github.com/saif-waseem/nascent-satellite/tree/fixes).** نسخة [development](https://github.com/saif-waseem/nascent-satellite/tree/development) محفوظة للإضافات بعد اكتمال الإصلاحات. يبقى [main](https://github.com/saif-waseem/nascent-satellite/tree/main) للإصدارات المعتمدة فقط.

من الهاتف، افتح [المتبقي والمنجز](docs/handoffs/CODEX-002.md) و[تكليف Gemini على فرع الإصلاحات](https://github.com/saif-waseem/nascent-satellite/blob/fixes/GEMINI.md) و[سجل التسليمات](https://github.com/saif-waseem/nascent-satellite/tree/fixes/docs/handoffs).

نقطة البداية للكاشير هي [po](po). صفحة [خريطة العمل](docs/WORK_MAP.md) تحدد التطبيقات المفعلة ومسارات البيانات والاختبارات. راجع [تسليم Codex](docs/handoffs/CODEX-001.md) ثم [طلب المراجعة من Gemini](GEMINI.md).

للبدء من نسخة مستقلة على Windows مع Flutter 3.44.8 وNode.js 24.20.0 وPowerShell 7، استخدم الأوامر الآتية.

```powershell
git clone --branch fixes https://github.com/saif-waseem/nascent-satellite.git gd-art-fixes
Set-Location gd-art-fixes
git switch -c gemini/activation-review
pwsh -File scripts/Test-Development.ps1
```

يفحص السكربت الشبكة المحلية والتطبيقات الخمسة وحزمة النماذج. أضف `-Offline` عند توفر الحزم محلياً. لا يتطلب تشغيل هذه الاختبارات إدخال رموز عملاء أو نشر قاعدة بيانات.

استخدم [نموذج التسليم](docs/handoffs/TEMPLATE.md) لكل دفعة عمل. وجّه مراجعة التفعيل إلى `fixes` واتبع [مسار اعتماد التغييرات](docs/WORK_MAP.md#branches). اعتماد الإصدار العام خطوة منفصلة. لا تتضمن هذه الشجرة حزم تثبيت أو مفاتيح توقيع.
