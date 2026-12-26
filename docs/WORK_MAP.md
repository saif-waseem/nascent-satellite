# خريطة تطوير GD ART

<a id="branches"></a>
## مسار اعتماد التغييرات

| الفرع | دوره | متى يتغير؟ |
|---|---|---|
| [fixes](https://github.com/saif-waseem/nascent-satellite/tree/fixes) | إصلاح أعطال النسخة الحالية | بعد مراجعة كل إصلاح واختبار الحالة التي فشلت سابقاً |
| [development](https://github.com/saif-waseem/nascent-satellite/tree/development) | نسخة مستقلة للإضافات | تستقبل الإصلاحات المعتمدة أولاً، ثم الميزات الجديدة في فروع منفصلة |
| [main](https://github.com/saif-waseem/nascent-satellite/tree/main) | مصدر الإصدار العام | بعد الاختبارات ومراجعة الفروقات وموافقة سيف على الإصدار |

بدأ فرعا العمل من لقطة مشتركة. تتعلق هذه القسمة بالشيفرة. لا تنشئ فروع Git قواعد Supabase أو Firebase مستقلة، فاستمر في استخدام المعاينات المحلية والبيانات الوهمية.

1. حالياً يرفع Gemini تقريره على `gemini/activation-review` ويطلب دمجه إلى `fixes`. يبدأ Codex من آخر إصلاح مقبول ويفتح فرعاً خاصاً بكل إصلاح. سجّل معرّف البداية في كل تقرير.
2. بعد اعتماد الإصلاحات، انقلها إلى `development` قبل أي إضافة. إذا بقي الفرع دون تغييرات مستقلة فاستخدم تقدماً مباشراً (fast-forward). عند التباعد راجع الفروقات عبر طلب دمج. لا تستخدم الدفع القسري.
3. اختبر كل إضافة على فرع مأخوذ من `development`. أعد تشغيل اختبارات المشروع، واختبر على الأجهزة المعنية، وسجّل النتيجة وخطة الرجوع. أبقِ أي إصلاح عاجل منفصلاً عن الميزات غير الجاهزة.
4. عند طلب نشر إصدار، قارن الفرع المرشح مع `main` كاملاً. فرع `main` يسبق لقطة العمل زمنياً، لذلك قد تشمل المقارنة تغييرات أقدم من الإصلاح الأخير. احتفظ بمعرّف الإصدار السابق، واعتمد إصداراً محدداً بعد موافقة سيف. رفع الشيفرة إلى الفرعين التجريبيين لا يحدّث تطبيقات العملاء.

## أين نعمل؟

| المكوّن | المسار المعتمد | نقاط البدء |
|---|---|---|
| الكاشير | [po](../po) | [اعتماد الرمز](../po/lib/core/services/pos_activation_service.dart) و[حماية الترخيص](../po/lib/core/widgets/license_check_wrapper.dart) و[ترتيب الأيقونات](../po/lib/features/common/presentation/widgets/dashboard_shortcuts.dart) |
| عقود السيارات | [cars_app](../ecommerce_saas/apps/cars_app) | [الترخيص](../ecommerce_saas/apps/cars_app/lib/core/services/cars_license.dart) ومجلد test |
| سوبر أدمن المالك | [super_admin](../ecommerce_saas/apps/super_admin) | [حفظ الاشتراكات](../ecommerce_saas/apps/super_admin/lib/core/services/super_admin_firestore_service.dart) و[واجهة الاشتراكات](../ecommerce_saas/apps/super_admin/lib/features/tenants/presentation/widgets/subscription_dialog.dart) |
| أدمن المتجر | [st](../st) | [الطلبات](../st/lib/features/orders/presentation/screens/admin_orders_screen.dart) والمنتجات والتقارير |
| متجر المشتري | [ua](../ua) | [تسجيل الطلب](../ua/lib/core/services/firestore_service.dart) و[بناء متجر مستقل](../scripts/Build-CustomerStore.ps1) |
| المشاركة | [pa/shared_models](../pa/shared_models) و[pa/shared_ui](../pa/shared_ui) | [Excel](../pa/shared_models/lib/src/services/product_workbook.dart) و[التراجع](../pa/shared_models/lib/src/services/catalog_undo.dart) و[التصنيفات](../pa/shared_models/lib/src/services/category_catalog.dart) |
| خدمات الأجهزة | [lan/flutter](../lan/flutter/lib) و[lan](../lan) | [بوابة الجهاز](../lan/flutter/lib/seat_guard.dart) و[خادم الشبكة](../lan/server.mjs) و[ترحيل الاشتراك](../lan/flutter/lib/transfer.dart) |
| الأعطال والطلبات | [gd_health](../gd_health) | [متابعة الطلبات](../gd_health/order_android/OrderWorker.kt) و[خدمة الأعطال](../supabase/functions/app-health/index.ts) |

سوبر أدمن يعتمد أيضاً على [نسخته من النماذج](../ecommerce_saas/packages/shared_models). راجع ملف pubspec لكل تطبيق قبل تعديل نموذج مشترك. مجلدات ecommerce_saas/apps/pos_app وstore_admin وuser_app قديمة أو للتوافق. لا تصدر كاشيراً ثانياً. اسم الحزمة في Dart هو pos_app حتى في الكاشير المعتمد. معرّف أندرويد المعتمد للكاشير هو `com.saas.ecommerce.user_app`، ويختلف عن متجر دار لندن ذي اللاحقة `.landan`.

## مسار البيانات وشروط القبول

1. يدير سوبر أدمن الاشتراك وعدد الأجهزة لكل متجر ووحدة. راجع [خدمة Supabase](../supabase/functions/device-license/index.ts) و[تعريف المقاعد](DEVICE_SEATS.sql) و[قواعد Firestore](../ecommerce_saas/firestore.rules). ابدأ بالتحقق من الرمز في Firestore ثم اعتماد المقعد في Supabase. افصل أسباب انتهاء المدة، وامتلاء المقاعد، وانقطاع الشبكة. التأكيد مطلوب عند اختلاف المتجر. عند فشل كتابة إحدى القاعدتين افحص إعادة المحاولة وحالة العرض بعد إعادة التشغيل.
2. الباقات للكاشير والعقود. A تحفظ بيانات التشغيل محلياً، وB تعتمد رئيسياً داخل الشبكة، وC_MONTHLY تضيف نسخة شهرية من الرئيسي، وD للمزامنة السحابية. اعتماد الجهاز ونقل الباقة عمليتان منفصلتان عن مزامنة المبيعات. لا تعِد تفسير C القديمة كباقة شهرية. أدمن المتجر مستقل عن باقات الكاشير والمتجر متاح للتصفح كضيف ويتطلب حساباً للطلب.
3. قبل نقل الباقة راجع [دليل النقل](TIER_TRANSFER.md) و[النسخ الشهرية](MONTHLY_MASTER.md). اختبر بجهازين افتراضيين، وقارن الأرصدة والفواتير والصفوف المفقودة بعد إعادة المحاولة. لا تستخدم مقعد عميل حقيقي. راجع [تعريف النقل](TIER_TRANSFER.sql) و[النسخ](MONTHLY_MASTER.sql) مع سجل الترحيلات الفعلي. ملفات SQL هنا مراجع، وتشغيلها كلها على مشروع قائم قد يغيّر وظائف منشورة.
4. تنبيهات الأعطال للمالك، والطلب الجديد لأدمن المتجر، والحالة للمشتري صاحب الطلب. الفحص الدوري في Android قد يتأخر. اختبر عزل الحسابات وتسجيل الخروج ومنع التكرار. لا تعتبر فلترة الواجهة دليلاً على صلاحيات الخادم.

## تشغيل واختبار

- اتبع [خطوات البدء](../README.md). لاختبار نقطة محددة ادخل مجلد التطبيق وشغّل `flutter test test/اسم_الملف.dart`. للاختبارات المحلية للشبكة استخدم `node --test lan/*.test.mjs` من الجذر.
- لمعاينة Windows المعزولة من داخل po أو cars_app أو super_admin نفّذ `flutter run -d windows -t tool/local_preview.dart --dart-define=GD_LOCAL_PREVIEW=true`. لا تستخدم مسار المعاينة لبناء نسخة عامة. لا تفترض عزل st وua عند تشغيلهما، واستخدم اختبارات محلية ببيانات وهمية.
- لنسخة التشغيل العادية نقطة الدخول هي `lib/main.dart`. عند تحضير Windows للكاشير والعقود استخدم [تجهيز مجلد master](../scripts/Add-WindowsMaster.ps1) على مخرجات نظيفة قبل الضغط. يلزم Node.js 24.20.0 على جهاز البناء. لا تنقل ملفات إعدادات أو مفاتيح جهاز فعلي.
- راجع [إعداد بناء Windows وAndroid](../.github/workflows/build-windows-android.yml). يستخدم po وst وua إعدادات العميل المطابقة من Firebase_Credentials عند البناء. عيّن GD_PROJECT_DIR إلى جذر النسخة عند استخدام منشئ المتاجر من سوبر أدمن على جهاز آخر. لا ترفع ملفات التوقيع أو أسرار الخادم. اختبر توافق التوقيع قبل تثبيت أي تحديث فوق نسخة سابقة.
- لا يوجد إصدار ويب للتسليم. تغييرات GitHub هنا لا تنشر تلقائياً قواعد Firestore أو وظائف Supabase. لا تدمج في main ضمن اختبار تطوير.

## توزيع العمل المقترح

| الأولوية | المسؤول | الناتج المطلوب |
|---|---|---|
| 1 | Gemini | مراجعة قراءة فقط لمسار تفعيل جهاز جديد وعودة التطبيق بعد قطع الاتصال. اكتب GEMINI-001 بالأدلة وفق [التكليف](../GEMINI.md). |
| 2 | Codex | مراجعة التقرير على نفس commit، إعادة إنتاج أي فشل باختبار ثم إصلاحه في فرع مستقل. |
| 3 | بالتناوب | اختبار شبكي بين حاسبتين وهاتف، ثم تنبيهات أندرويد على هاتف حقيقي. وثّق ما جُرّب فعلاً وما بقي. |

كل دفعة تبدأ من آخر commit متفق عليه وتنتهي بملف تسليم جديد. إذا اختلفت النتائج سجّل الفرق وبيئة الاختبار قبل الدمج.
