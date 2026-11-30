import SwiftUI

struct RafiSignGuideView: View {
    var body: some View {
        List {
            Section {
                Text("دليل RafiSign — البداية والإصلاح")
            }

            Section(header: Text("قبل تسجيل الدخول")) {
                Label("ملف الإقران جاهز من خطوة الإقران الذاتي بوضع المطوّر", systemImage: "checkmark.circle")
                Label("تطبيق LocalDevVPN مثبّت ومتصل", systemImage: "checkmark.circle")
                Label("وضع المطوّر مفعّل (من الإعدادات ← الخصوصية والأمان ← وضع المطوّر، ثم إعادة تشغيل)", systemImage: "checkmark.circle")
                Label("متصل بشبكة Wi-Fi", systemImage: "checkmark.circle")
            }

            Section(header: Text("إعداد Anisette — مرة واحدة فقط")) {
                Text("١. افتح إعدادات SideStore داخل RafiSign")
                Text("٢. أوقف «On-Device Anisette» وأعد التشغيل إذا طلب")
                Text("٣. من «Anisette Servers» اختر «SideStore (New)» وأوقف «Auto Rotation»")
                Text("٤. من «Anisette Client Configuration» اضبط «Client Info» على: MacBookPro13,3 — Mac OS X;10.12.6;16G29 — akd")
                Text("٥. من «Anisette Client Configuration» اختر «Remote Server Sync» ثم «Fetch» ثم «Save as Overrides»")
                Text("٦. اختر «Reset adi.pb» واترك خيار إبقاء الترويسات (Keep Headers) مفعّلاً")
                Text("٧. سجّل الدخول مرة واحدة وانتظر — أول محاولة قد تأخذ دقيقة؛ لا تكرر المحاولات بسرعة حتى لا يوقف Apple الدخول مؤقتاً")
            }

            Section(header: Text("إذا طلع لك خطأ")) {
                VStack(alignment: .leading) {
                    Text("‎-80045/80046")
                    Text("Apple رفضت الدخول لعدم تطابق إعدادات الهوية")
                    Text("الإجراء: نفّذ إعداد Anisette بالأعلى ثم سجّل من جديد")
                }

                VStack(alignment: .leading) {
                    Text("503")
                    Text("خادم Apple يرفض الاتصال حالياً")
                    Text("الإجراء: بدّل خادم Anisette، وإذا بقى انتظر ساعة وحاول")
                }

                VStack(alignment: .leading) {
                    Text("401 عند الدخول")
                    Text("Apple ترفض بصمة الجهاز الحالية")
                    Text("الإجراء: أعد ضبط Client Info كما في إعداد Anisette ثم Reset adi.pb وسجّل من جديد")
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
