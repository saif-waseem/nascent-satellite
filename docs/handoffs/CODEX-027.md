# CODEX-027 • الكاشير والعمل دون اتصال

Codex • 2026-12-30 • codex/queue-027 من fixes عند 7fffed6 • متابعة CODEX-026

- يعرض lan/flutter/lib/upload_bar.dart عدد العمليات المتبقية والمؤكدة. يحصر po/lib/core/providers/sync_status_provider.dart العدّ في المتجر الجاري ويستأنف على عودة الشبكة. يظهر الشريط في dashboard_screen.dart على الحاسبة والهاتف.
- في po/lib/features/products/data/product_repository.dart تنتظر عمليات المنتجات الحفظ المحلي لا استجابة الشبكة. يتولى sales_repository.dart إرسال مخزون الفاتورة ضمن مساره دون تكرار. أضيفت مهل لطلبات النسخ الاحتياطي في خدمات Firebase REST.
- في po شغّل flutter test --no-pub -j 2 مع SUPABASE_URL محلي على 38976 ومفتاح اختباري. نجح 108 وتخطّى 12 مشروطة بمنفذ الترخيص. أعد تشغيل test/device_seat_recovery_test.dart على 38972 فنجحت 13. تشمل الاختبارات seat_entry_test.dart وupload_progress_test.dart وتخزين ويندوز بعد إعادة التشغيل. لا اختبار لعتاد العميل أو الشبكة الفعلية.
- لا تغيير في قواعد البيانات. الرجوع بإعادة بناء المرجع السابق بعد تفريغ الطابور أو حفظ نسخة محلية منه. لا تمسح بيانات التطبيق. الإصدار المثبت لا يتغيّر بمجرد رفع الكود.
