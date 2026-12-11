OpenDub — نسخة Mac Intel (macOS 11 Big Sur فما فوق)
=====================================================

شنو هاد المشروع؟
OpenDub هو استوديو لدبلجة الفيديو بالذكاء الاصطناعي محلياً (تفريغ الكلام، تحديد المتكلمين، الترجمة، توليد الصوت بنفس الصوت، تصدير الفيديو).
هاد النسخة تعدّلات باش تخدم على Mac Intel بـ macOS 11.7 (Big Sur)، بلا GPU، RAM 16GB.

شنو تبدّل على النسخة الأصلية؟
- الأصلية كتخدم غير على Apple Silicon وmacOS 14+. دابا كتخدم على Intel x86_64.
- .NET 10 ما كيخدمش على Big Sur، فتحوّل التطبيق لـ .NET 7 (آخر نسخة كتخدم على macOS 10.15 / 11). التغييرات فالكود صغيرة (ملف NetCompat.cs + PlatformInfo.cs + سطرين فالمحركات).
- audio.cpp وllama.cpp كيتبناو من الكود المصدري (نفس الـ commit المثبّت فالأصلي) بـ macOS 11 كحد أدنى وبـ CPU/AVX2 فقط (بلا Metal).
- FFmpeg/FFprobe: نسخ x86_64 ثابتة (تأكدت: الحد الأدنى 10.13 و 11.0).
- VLC: النسخة الرسمية intel64 كتتحط داخل التطبيق.
- المحركات كتخدم على CPU فقط، والتطبيق ما كيحاولش يشغل Metal على Intel.

كيفاش تبني الـ DMG (GitHub Actions)؟
1) دير repository جديد فـ GitHub. خليه Public: الـ Actions فيه بلا حدود وبلا ثمن، أما الـ Private كيستهلك دقائق macOS (كتحسب x10 والرصيد المجاني صغير).
2) حمّل كل محتوى هاد الدوسي (بما فيهم الدوسي المخفي .github) فالـ repository.
   فـ Finder: Cmd+Shift+. باش تبان الدوسيات المخفية. خاص يبان .github/workflows/build-macos-intel-dmg.yml فالـ repo.
3) من تاب Actions اختار "Build OpenDub DMG (macOS Intel, Big Sur+)" ثم Run workflow.
4) كتسنى تقريباً 40 حتى 90 دقيقة (كيبني audio.cpp وllama.cpp). المرة الجاية أسرع حيت كيتخبّاو فالـ cache.
5) فاش يسالي، نزّل الـ Artifact اللي سميتو OpenDub-macOS-Intel-DMG، فيه ملف .dmg.
6) افتح الـ artifact build-reports تلقى تقرير minos-report.txt (الحد الأدنى ديال macOS لكل ملف) وself-check.txt.

كيفاش تثبّت؟
1) افتح الـ DMG وجرّ OpenDub لـ Applications.
2) أول مرة: كليك يمين على OpenDub ثم Open ثم Open. إلا ما خدمش، فـ Terminal:
     xattr -cr /Applications/OpenDub.app
3) فأول تشغيل كيخرج Setup assistant كيحمّل 6 موديلات (تقريباً 8 GiB). خصك إنترنت ومساحة 20GB على الأقل.

نصائح للأداء (Intel بلا GPU)
- IndexTTS2.5 على CPU بطيء بزاف. جرّب أول مرة بفيديو قصير (30 حتى 60 ثانية).
- سدّ التطبيقات الأخرى (خاصة Chrome) باش RAM 16GB تكفي (الموديلات كبار).
- Settings ← Advanced: خلّي Backend وTranslation backend على auto أو cpu. Threads: جرّب عدد الأنوية الحقيقية.
- العملية الأولى كتحمّل الموديل (دقائق) والطلبات الموالية أسرع.
- المعالج خاصو يدعم AVX2 (أي Mac Intel من 2013 فما فوق تقريباً).

مشاكل ممكنة وكيفاش نصلحوها
- إلا فشل الـ workflow: افتح الـ log، وصيفط لي آخر 50 سطر من الخطوة اللي فشلات.
- إلا ظهرات رسالة FAIL فـ minos-report.txt: معناها ملف مبني عندنا كيطلب macOS أحدث من Big Sur.
- إلا فـ build-info.json لقيتي libcxxAvailabilityFallback = true: معناها السكريبت استعمل حل بديل باش يبني، وخاص تجرب التطبيق على Big Sur مزيان.
- مهم: هاد النسخة ما تجرباتش على Mac حقيقي (ما كاينش عندي Mac ولا .NET SDK فبيئتي). التجربة الأولى هي الـ build ديال GitHub. إلا وقع خطأ فالـ build، صيفطو لي وغنصلحو.

الرخص
OpenDub بـ MIT، لكن الموديلات (IndexTTS = bilibili license) وFFmpeg/VLC عندهم رخصهم. شوف THIRD-PARTY-NOTICES.md وملف licenses.
