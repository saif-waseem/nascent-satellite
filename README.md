# GD ART

فرع التعاون هو `development`. نقطة البداية للكاشير هي [po](po). صفحة [خريطة العمل](docs/WORK_MAP.md) تحدد التطبيقات المفعلة ومسارات البيانات والاختبارات. راجع [تسليم Codex](docs/handoffs/CODEX-001.md) ثم [طلب المراجعة من Gemini](GEMINI.md).

للبدء من نسخة مستقلة على Windows مع Flutter 3.44.8 وNode.js 24.20.0 وPowerShell 7، استخدم الأوامر الآتية.

```powershell
git clone --branch development --single-branch https://github.com/saif-waseem/nascent-satellite.git gd-art-dev
Set-Location gd-art-dev
git switch -c gemini/activation-review
pwsh -File scripts/Test-Development.ps1
```

يفحص السكربت الشبكة المحلية والتطبيقات الخمسة وحزمة النماذج. أضف `-Offline` عند توفر الحزم محلياً. لا يتطلب تشغيل هذه الاختبارات إدخال رموز عملاء أو نشر قاعدة بيانات.

استخدم [نموذج التسليم](docs/handoffs/TEMPLATE.md) لكل دفعة عمل. افتح طلب دمج إلى `development` بعد التحقق. اعتماد الإصدار العام خطوة منفصلة. لا تتضمن هذه الشجرة حزم تثبيت أو مفاتيح توقيع.
