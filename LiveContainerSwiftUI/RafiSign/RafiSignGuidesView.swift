//
//  RafiSignGuidesView.swift
//  RafiSign 2.5.1 (W7) — the «شلون أسوي…؟» guides section
//  (rafisign-guides-design.md §3): a task picker organised by
//  INTENT ("I want to install an app someone sent me"), not by
//  topic. Doors: a header row at the top of the Apps tab (the
//  primary door — RafiSignGuidesHeaderRow in RafiSignHomeViews)
//  and a Settings row under «دليل البداية والإصلاح».
//
//  The old RafiSignGuideView is NOT forked: it is the «مرجع سريع»
//  appendix, reached from the bottom of this view — its copy is
//  untouched and every existing link to it keeps working.
//
//  Copy is the design's §3.3 verbatim; every quoted label was
//  verified byte-for-byte at its render site (see the W7 label
//  check) — including the two the tour quoted first («ثبت مِلَفّ
//  IPA», «ضع للصفحه الرئيسية»), whose app spelling is copied,
//  never "corrected".
//

import SwiftUI

// MARK: - Guide data (T1–T10)

struct RafiSignGuide: Identifiable {
    struct Step {
        var text: String
        /// A quoted control label standing alone on its own line.
        var standalone: String? = nil
        /// Prose that continues after the standalone line.
        var trailing: String? = nil
        /// A side note under the step (T2's in-app alternative).
        var extra: String? = nil
        /// The step ends inside the repair screen — offer the
        /// «افتحها هسه» deep link under it.
        var opensRepair: Bool = false
    }

    let id: String
    let title: String
    let icon: String
    var steps: [Step]
    /// T3 is an explanation page, not a chore: its steps render
    /// as unnumbered paragraphs.
    var isExplanation: Bool = false
    var note: String? = nil
}

enum RafiSignGuides {
    static let all: [RafiSignGuide] = [
        RafiSignGuide(
            id: "t1", title: "أثبّت تطبيق من الكتالوج", icon: "bag",
            steps: [
                .init(text: "افتح تبويب «الكتالوج» أسفل الشاشة."),
                .init(text: "دور على التطبيق اللي تريده، واضغط «تثبيت» بصفه."),
                .init(text: "أول شاشة توريك «شنو هذا التطبيق» — اسمه ونسخته وحجمه. اضغط «كمّل»."),
                .init(text: "شاشة «الفحص» توريك نتيجة فحص الملف: «الفحص: نظيف» يعني كمّل عادي."),
                .init(text: "بشاشة «وين يعيش التطبيق» اختار «داخل رافي ساين» — هذا الاختيار ما ياخذ من حصّتك شي."),
                .init(text: "انتظر مراحل «جاري التثبيت» تخلص: «تنزيل الملف»، بعدها «توقيع التطبيق»، بعدها «تثبيت التطبيق»."),
                .init(text: "من تطلع «تثبّت بنجاح» اضغط «افتح التطبيق» حتى تجربه رأساً."),
            ]),
        RafiSignGuide(
            id: "t2", title: "أثبّت ملف تطبيق وصلني (من محادثة أو ملف)", icon: "tray.and.arrow.down",
            steps: [
                .init(text: "افتح الملف من التطبيق اللي وصلك بيه، واضغط زر المشاركة مال النظام."),
                .init(text: "اختار من قائمة المشاركة:", standalone: "رافي ساين"),
                .init(text: "اضغط الزر:", standalone: "ثبّت هذا التطبيق في رافي ساين"),
                .init(text: "راح تنفتح نفس شاشات التثبيت مال الكتالوج: «شنو هذا التطبيق»، «الفحص»، «وين يعيش التطبيق» — كمّلها مثل ما هي.",
                      extra: "بديل من داخل التطبيق: من تبويب «التطبيقات» اضغط زر + واختار «ثبت مِلَفّ IPA»."),
            ]),
        RafiSignGuide(
            id: "t3", title: "شنو الفرق بين «تطبيق حقيقي» و«داخل رافي ساين»؟", icon: "questionmark.circle",
            steps: [
                .init(text: "«تطبيق حقيقي»: «ينزل على شاشتك الرئيسية باسمه وصورته الأصلية» و «ياخذ خانة وحدة من حصّة أبل». الحصّة ٣ خانات بس، ورافي ساين نفسه ياخذ وحدة — والسطر «التطبيقات الحقيقية: مستعمل … من 3 — باقي …» يبين جدامك بكل تثبيت."),
                .init(text: "«داخل رافي ساين»: «يشتغل من قائمة تطبيقاتي — ما ياخذ خانة من الحصّة» و«ينفتح من داخل رافي ساين». بدون حد عددي عملي — ثبّت بيه كلشي، وخَلِّ الخانات الحقيقية للتطبيقات اللي تريدها على شاشتك الرئيسية."),
                .init(text: "الاثنين شهادتهم تتجدد بنفس الطريقة، والاثنين يشتغلون بدون نت بعد التثبيت."),
            ],
            isExplanation: true),
        RafiSignGuide(
            id: "t4", title: "أجدّد الشهادة", icon: "checkmark.shield",
            steps: [
                .init(text: "افتح رافي ساين — التجديد يصير وحدُه بأول فتح عادةً، وحالتك تبين فوك: «الشهادة: باقي … يوم»."),
                .init(text: "إذا تريد تجدّد بإيدك هسه: اضغط الزر اللي بصفه:", standalone: "جدّد الشهادة هسه"),
                .init(text: "انتظر نتيجة التجديد تطلع جدامك — النتيجة المعروضة هي المؤكدة بس."),
                .init(text: "من شاشة «إصلاح» هم تكدر: اضغط «جدّد هسه» من قسم «حالة الشهادة».", opensRepair: true),
            ],
            note: "ملاحظة: لا تحتاج نت سريع ولا حاسبة — بس خَلِّ الـVPN مشتغل إذا طلب."),
        RafiSignGuide(
            id: "t5", title: "أحط تطبيق على الشاشة الرئيسية", icon: "plus.app",
            steps: [
                .init(text: "من تبويب «التطبيقات»، اضغط مطولاً على التطبيق اللي تريده."),
                .init(text: "اختار:", standalone: "ضع للصفحه الرئيسية"),
                .init(text: "راح ينضاف اختصار على شاشتك الرئيسية يفتح التطبيق مباشرة."),
            ]),
        RafiSignGuide(
            id: "t6", title: "أبدّل بين تطبيقين مفتوحين", icon: "rectangle.stack",
            steps: [
                .init(text: "إذا أكو ضيوف شغالين، يبين فوك قائمة تطبيقاتك السطر: «ضيوف شغالين هسه: … — بدّل بينهم»"),
                .init(text: "اضغط «بدّل» واختار التطبيق اللي تريد تروح له."),
                .init(text: "هم تكدر تبدّل من مبدّل تطبيقات النظام (اسحب من أسفل الشاشة ووكف بنصها) — كل ضيف إله بطاقته هناك."),
            ]),
        RafiSignGuide(
            id: "t7", title: "أحدّث رافي ساين", icon: "arrow.up.circle",
            steps: [
                .init(text: "من تبويب «الإعدادات» اضغط «إصلاح».", opensRepair: true),
                .init(text: "انزل لقسم «تحديث رافي ساين» — إذا أكو نسخة أحدث راح يبين: «أكو نسخة أحدث: …»."),
                .init(text: "التحديث يصير من رافي بوت: «افتح a-Shell واكتب:»", standalone: "rafiboot update"),
                .init(text: "من يخلص التحديث، افتح رافي ساين — راح يفحص نفسه مرة وحدة ويوريك النتيجة."),
            ]),
        RafiSignGuide(
            id: "t8", title: "أصلّح الاقتران", icon: "link",
            steps: [
                .init(text: "من تبويب «الإعدادات» اضغط «إصلاح»، وانزل لقسم «الاقتران».", opensRepair: true),
                .init(text: "البطاقة توريك حالة ملف الاقتران بالضبط — مثل «ملف الاقتران موجود» أو «ما كو ملف اقتران»."),
                .init(text: "إذا الإصلاح من الجهاز متاح على نظامك، اضغط:",
                      standalone: "إصلاح الاقتران من الجهاز",
                      trailing: "وخَلِّ الشاشة مفتوحة واتبع الرقم اللي يطلع."),
                .init(text: "إذا البطاقة كالت الإصلاح من الجهاز لسا ما تفعّل على جهازك، الطريق المضمون: افتح a-Shell وشغّل سطر تثبيت رافي بوت من جديد — الاقتران يتصلح بنفس الجلسة."),
            ]),
        RafiSignGuide(
            id: "t9", title: "تطبيق ما يفتح — شنو أسوي؟", icon: "wrench.and.screwdriver",
            steps: [
                .init(text: "لا تحذف شي. افتح رافي ساين أول."),
                .init(text: "شوف سطر الشهادة فوك: «الشهادة: باقي … يوم» — إذا الشهادة خالصة، اضغط «جدّد الشهادة هسه»."),
                .init(text: "إذا الشهادة زينة: من «الإعدادات» ← «إصلاح»، ومن قسم «شهادة توقيع الضيوف» اضغط «حدّث شهادة توقيع الضيوف».", opensRepair: true),
                .init(text: "إذا بعدها ما فتح: من نفس شاشة الإصلاح انزل لـ«تقرير التشخيص» واضغط «إرسال تقرير لرافي» — التقرير ما بيه حسابك ولا بياناتك."),
            ]),
        // RafiSign 2.5.1 (giant-audit F-4): the link-opening
        // guide A3 flagged as missing — T2 covers file shares
        // only. Copy-only; every quoted label is label-checked
        // (the «دائماً» toggle's line is the share picker's own,
        // quoted with «…» where the app's name interpolates).
        RafiSignGuide(
            id: "t10", title: "أفتح رابط بداخل تطبيق", icon: "arrow.up.forward.app",
            steps: [
                .init(text: "افتح المحادثة أو الصفحة اللي بيها الرابط، واضغط زر المشاركة مال النظام على الرابط."),
                .init(text: "اختار من قائمة المشاركة:", standalone: "رافي ساين"),
                .init(text: "راح تنفتح قائمة تطبيقاتك — اضغط التطبيق اللي تريد الرابط ينفتح بيه (مثل يوتيوب المعدّل)، والرابط ينفتح بداخله رأساً."),
                .init(text: "حتى ما يسألك كل مرة: فعّل المفتاح اللي بصفة التطبيق، وسطرُه:", standalone: "دائماً افتح روابط هذا الموقع بـ…",
                      trailing: "من المرة الجاية، مشاركة أي رابط من نفس الموقع تفتحه بنفس التطبيق رأساً بدون قائمة."),
            ],
            note: "ملاحظة: الدوس على الرابط من المحادثة مباشرة ما يفتحه هنا — أبل تنطي روابط كل موقع لتطبيقه الرسمي بس. شارك الرابط إلى رافي ساين وينفتح داخل التطبيق المعدّل اللي تختاره."),
    ]
}

// MARK: - The guides view

struct RafiSignGuidesView: View {
    @EnvironmentObject var sharedModel: SharedModel

    var body: some View {
        List {
            Section(header: Text("شلون أسوي…؟")) {
                ForEach(RafiSignGuides.all) { guide in
                    NavigationLink {
                        RafiSignGuidePage(guide: guide)
                    } label: {
                        Label(guide.title, systemImage: guide.icon)
                    }
                }
            }

            // §4.3: the reset rows clear exactly the teaching keys
            // — never RafiSignOnboardingCompleted.v1, never a
            // seed flag.
            Section(header: Text("إعادة الشروحات")) {
                Button("إعادة شرح البداية") {
                    RafiSignExplainer.requestReplay()
                    sharedModel.selectedTab = .apps
                }
                Button("إعادة شرح التطبيقات") {
                    RafiSignAppsTour.requestReplay()
                    sharedModel.selectedTab = .apps
                }
                Button("إعادة إظهار الشروحات") {
                    RafiSignJITCards.resetAll()
                }
            }

            Section(header: Text("مرجع سريع")) {
                NavigationLink {
                    RafiSignGuideView()
                } label: {
                    Text("الدليل الكامل — قبل تسجيل الدخول، والأخطاء وحلولها")
                }
            }
        }
        .navigationTitle("شلون أسوي…؟")
    }
}

// MARK: - One guide's page

struct RafiSignGuidePage: View {
    let guide: RafiSignGuide

    private static let numerals = ["١", "٢", "٣", "٤", "٥", "٦", "٧", "٨", "٩"]

    var body: some View {
        List {
            Section {
                ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                    stepRow(index: index, step: step)
                }
            }
            if let note = guide.note {
                Section {
                    Text(note)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(guide.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func stepRow(index: Int, step: RafiSignGuide.Step) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                if !guide.isExplanation {
                    Text(Self.numerals[index])
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                Text(step.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let standalone = step.standalone {
                Text(standalone)
                    .font(.body.bold())
                    .padding(.leading, guide.isExplanation ? 0 : 24)
            }
            if let trailing = step.trailing {
                Text(trailing)
                    .padding(.leading, guide.isExplanation ? 0 : 24)
            }
            if let extra = step.extra {
                Text(extra)
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.leading, guide.isExplanation ? 0 : 24)
            }
            if step.opensRepair {
                NavigationLink {
                    RafiSignRepairView()
                } label: {
                    Text("افتحها هسه")
                }
                .padding(.leading, guide.isExplanation ? 0 : 24)
            }
        }
        .padding(.vertical, 2)
    }
}
