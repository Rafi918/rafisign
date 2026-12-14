import SwiftUI

struct RafiSignGuideView: View {
    /// 2.6.4: armed once by the identity migration when this device
    /// carried the old rejected identity — see
    /// RafiSignSettingsGuard.adiResetGuidanceKey.
    @State private var showAdiResetGuidance =
        UserDefaults.standard.bool(forKey: RafiSignSettingsGuard.adiResetGuidanceKey)

    var body: some View {
        List {
            Section {
                Text("دليل RafiSign — البداية والإصلاح")
            }

            if showAdiResetGuidance {
                Section(header: Text("تحديث الهوية — خطوة لمرة واحدة عند الحاجة")) {
                    Text("حدّثنا بصمة الجهاز المضبوطة منّا إلى بصمة أحدث تقبلها Apple. إذا التجديد وتسجيل الدخول شغالين طبيعي، لا تسوي أي شي.")
                    Text("فقط إذا طلع لك خطأ ‎-22410 أو رفض تسجيل الدخول: افتح SideStore داخل RafiSign ثم الإعدادات ثم «User Customizations» ثم «Reset adi.pb»، وخلّي خيار إبقاء الترويسات (Keep Headers) مفعّلاً، ثم «Reset & Sign Out»، وبعدها سجّل الدخول مرة واحدة فقط وانتظر.")
                    Text("تنبيه: هذي الخطوة تسجّل خروجك من SideStore، فلا تنفّذها إلا إذا احتجتها فعلاً.")
                    Button("فهمت — لا تعرضها بعد") {
                        UserDefaults.standard.set(false, forKey: RafiSignSettingsGuard.adiResetGuidanceKey)
                        showAdiResetGuidance = false
                    }
                }
            }

            Section {
                NavigationLink {
                    RafiSignRepairView()
                } label: {
                    Text("شاشة الإصلاح — حالة الشهادة والإعدادات والتقرير")
                }
                NavigationLink {
                    RafiSignOnboardingView()
                } label: {
                    Text("إعداد البداية خطوة بخطوة")
                }
            }

            Section(header: Text("قبل تسجيل الدخول")) {
                Label("ملف الإقران جاهز من خطوة الإقران الذاتي بوضع المطوّر", systemImage: "checkmark.circle")
                Label("تطبيق LocalDevVPN مثبّت ومتصل", systemImage: "checkmark.circle")
                Label("وضع المطوّر مفعّل (من الإعدادات ← الخصوصية والأمان ← وضع المطوّر، ثم إعادة تشغيل)", systemImage: "checkmark.circle")
                Label("متصل بشبكة Wi-Fi", systemImage: "checkmark.circle")
            }

            Section(header: Text("إعداد Anisette — مضبوطة منّا مسبقاً")) {
                Text("١. افتح إعدادات SideStore داخل RafiSign")
                Text("٢. «On-Device Anisette» مطفأة منّا مسبقاً — تأكد فقط أنها مطفأة، وأعد التشغيل إذا طلب")
                Text("٣. خادم Anisette مضبوط منّا على «SideStore (New)» والتدوير التلقائي مطفأ — تأكد فقط من «Anisette Servers»")
                Text("٤. «Client Info» مضبوطة منّا على بصمة MacBookPro18,3 (Mac OS X;26.6;25F84 — akd) — تأكد فقط من «Anisette Client Configuration»")
                Text("٥. خطوة «Remote Server Sync» ثم «Fetch» ثم «Save as Overrides» غير مطلوبة — ضبطناها عنك؛ نفّذها فقط إذا بدّلت الخادم بنفسك")
                Text("٦. «Reset adi.pb» لا تحتاجها أول مرة — فقط إذا طلبها إصلاح خطأ بالأسفل، واترك خيار إبقاء الترويسات (Keep Headers) مفعّلاً")
                Text("٧. سجّل الدخول مرة واحدة وانتظر — أول محاولة قد تأخذ دقيقة؛ لا تكرر المحاولات بسرعة حتى لا يوقف Apple الدخول مؤقتاً")
            }

            Section(header: Text("إذا ضيف ما فتح")) {
                Text("١. شهادة توقيع الضيوف تتحدث تلقائياً عند كل تشغيل — عادةً ما تحتاج تسوي أي شي")
                Text("٢. أو حدّثها من شاشة الإصلاح بضغطة «حدّث شهادة توقيع الضيوف»")
                Text("٣. للاحتياط اليدوي: افتح تبويب «الإعدادات»")
                Text("٤. انزل لقسم «بدون-JIT» — ابحث عن هذا النص بالضبط")
                Text("٥. اضغط «حدث الشهادة من SideStore» — ابحث عن هذا النص بالضبط")
                Text("٦. لا تضغط «حذف الشهادة» أبداً — هذا يمسح الشهادة بدل ما يحدّثها")
                Text("٧. لعرض حالة الشهادة: اضغط «تشخيص وضع بدون-JIT» من نفس القسم")
            }

            Section(header: Text("نوافذ الضيوف")) {
                Text("١. من «الإعدادات» ← «وضع متعدد المهام»: «تخطي شاشة الإنتهاء» و«إعادة تشغيل التطبيق تلقائياً بعد انتهاء التطبيق» مضبوطة منّا مسبقاً — خلّها مشتغلة")
                Text("٢. إذا طلعت نافذة ضيف مكبّرة: من قائمة عنوان النافذة حرّك منزلق «تغيير الحجم» إلى ١٫٠ — هذا هو الحجم الطبيعي")
            }

            Section(header: Text("إذا طلع لك خطأ")) {
                VStack(alignment: .leading) {
                    Text("‎-80045/80046")
                    Text("Apple رفضت الدخول لعدم تطابق إعدادات الهوية")
                    Text("الإجراء: تأكد أن إعدادات Anisette المضبوطة منّا بالأعلى مثل ما هي ثم سجّل من جديد")
                }

                VStack(alignment: .leading) {
                    Text("‎-22410")
                    Text("بيانات التهيئة القديمة ما تطابق بصمة الجهاز الحالية")
                    Text("الإجراء: من إعدادات SideStore ثم «User Customizations» نفّذ «Reset adi.pb» مع إبقاء الترويسات (Keep Headers) مفعّلاً، ثم سجّل الدخول مرة واحدة فقط")
                }

                VStack(alignment: .leading) {
                    Text("503")
                    Text("خادم Apple يرفض الاتصال حالياً")
                    Text("الإجراء: بدّل خادم Anisette، وإذا بقى انتظر ساعة وحاول")
                }

                VStack(alignment: .leading) {
                    Text("401 عند الدخول")
                    Text("Apple ترفض بصمة الجهاز الحالية")
                    Text("الإجراء: تأكد أن «Client Info» المضبوطة منّا مثل ما هي ثم Reset adi.pb وسجّل من جديد")
                }

                VStack(alignment: .leading) {
                    Text("ملف إقران غير صالح")
                    Text("ملف الإقران انتهى أو لم يصل")
                    Text("الإجراء: أعد خطوة الإقران الذاتي من إعدادات وضع المطوّر")
                }

                VStack(alignment: .leading) {
                    Text("7460")
                    Text("عندك شهادة شغالة من قبل")
                    Text("الإجراء: لا تفعل شيئاً — جدّد من قسم الشهادات داخل التطبيق")
                }

                VStack(alignment: .leading) {
                    Text("شهادة منتهية")
                    Text("انتهت الشهادة")
                    Text("الإجراء: افتح RafiSign ودَع التجديد يعمل")
                }

                VStack(alignment: .leading) {
                    Text("محاولات متكررة")
                    Text("Apple أوقفت المحاولات مؤقتاً")
                    Text("الإجراء: انتظر بضع ساعات دون محاولة")
                }
            }
        }
    }
}

