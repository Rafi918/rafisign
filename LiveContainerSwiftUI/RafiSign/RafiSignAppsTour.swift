//
//  RafiSignAppsTour.swift
//  RafiSign batch 2 (pass 2c): the first-entry guided tour of the
//  apps tab.
//
//  The first time a student opens «التطبيقات», a bottom card walks
//  him through the page in front of him — one idea per step, plain
//  Arabic, each step naming the control and where it sits (words +
//  a simple arrow hint, no anchor geometry). It shows once per
//  install (RafiSignAppsTourDone.v1 in the standard defaults — the
//  same domain as RafiSignOnboardingCompleted.v1); the repair
//  screen's «إعادة شرح التطبيقات» row clears the flag and replays
//  it for students who skipped it.
//
//  A deep-link launch always wins over the tour: LCAppListView
//  only offers the tour on a plain entry (no pending deep link,
//  no launch handled moments ago), and handleURL drops the card
//  if a link arrives while it is up.
//

import SwiftUI

enum RafiSignAppsTour {
    static let doneKey = "RafiSignAppsTourDone.v1"
    static let replayNotification = Notification.Name("RafiSignAppsTourReplay")

    static var isDone: Bool { UserDefaults.standard.bool(forKey: doneKey) }

    static func markDone() {
        UserDefaults.standard.set(true, forKey: doneKey)
    }

    /// Repair-screen replay: clear the one-time flag and tell the
    /// apps list (if it is alive) to offer the tour right away. If
    /// the list is not there to hear it, the cleared flag makes
    /// the next plain entry show the tour on its own.
    static func requestReplay() {
        UserDefaults.standard.removeObject(forKey: doneKey)
        NotificationCenter.default.post(name: replayNotification, object: nil)
    }

    // MARK: Deep-link guard

    private static var lastDeepLinkHandledAt: Date?

    /// Called from LCAppListView.handleURL — every deep link the
    /// apps list consumes funnels through there.
    static func noteDeepLinkHandled() {
        lastDeepLinkHandledAt = Date()
    }

    /// A launch handled moments ago still owns the screen (its
    /// scene is coming up), so an onAppear racing it must not pop
    /// the tour over the launch.
    static var deepLinkHandledRecently: Bool {
        guard let at = lastDeepLinkHandledAt else { return false }
        return Date().timeIntervalSince(at) < 5
    }
}

struct RafiSignAppsTourView: View {
    var onFinish: () -> Void

    @State private var stepIndex = 0

    private struct Step {
        let icon: String
        let title: String
        let body: String
        let hintIcon: String
        let hint: String
    }

    // Every quoted label below is the exact on-screen text — the
    // app's own ar strings and the hardcoded tab labels (sources
    // listed key by key in the pass-2c change report).
    private let steps: [Step] = [
        Step(icon: "square.stack.3d.up.fill",
             title: "هنا تطبيقاتك",
             body: "هاي صفحة «تطبيقاتي» — كل تطبيق تثبته يعيش هنا، ومن هنا تشغّله.",
             hintIcon: "arrow.down",
             hint: "تبويب «التطبيقات» — أسفل الشاشة"),
        Step(icon: "plus",
             title: "تثبيت تطبيق جديد",
             body: "اضغط زر + واختار «ثبت مِلَفّ IPA» إذا عندك ملف التطبيق، أو «ثبت من رابط». والتطبيقات الجاهزة للتثبيت تلقاها بتبويب «الكتالوج».",
             hintIcon: "arrow.up",
             hint: "زر + — أعلى الشاشة"),
        Step(icon: "play.fill",
             title: "تشغيل التطبيق",
             body: "اضغط على أي تطبيق حتى يفتح — يفتح بملء الشاشة مثل أي تطبيق طبيعي. وتكدر تشغّل أكثر من تطبيق بنفس الوقت وتبدّل بينهم من مبدّل التطبيقات مال النظام.",
             hintIcon: "hand.tap",
             hint: "اضغط على أي تطبيق بالقائمة جدامك"),
        Step(icon: "plus.app",
             title: "اختصار على الشاشة الرئيسية",
             body: "اضغط مطولاً على التطبيق واختار «ضع للصفحه الرئيسية» حتى يصير إله اختصار يفتحه مباشرة من شاشتك الرئيسية.",
             hintIcon: "hand.tap",
             hint: "اضغط مطولاً على أي تطبيق بالقائمة"),
        Step(icon: "wrench.and.screwdriver",
             title: "إذا صارت مشكلة",
             body: "افتح «إصلاح» من تبويب «الإعدادات» — يصلّح أغلب المشاكل وحده. والشهادة تتجدد وحدها هم، ما عليك تسوي أي شي.",
             hintIcon: "arrow.down",
             hint: "تبويب «الإعدادات» — أسفل الشاشة"),
    ]

    private var isLastStep: Bool { stepIndex == steps.count - 1 }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()

            VStack {
                Spacer()
                card
            }
        }
    }

    private var card: some View {
        let step = steps[stepIndex]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: step.icon)
                    .font(.title3)
                Text(step.title)
                    .font(.headline)
                Spacer()
                Text("خطوة \(stepIndex + 1) من \(steps.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(step.body)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Label(step.hint, systemImage: step.hintIcon)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("تخطي الشرح") { finish() }
                    .foregroundStyle(.secondary)
                Spacer()
                Button(isLastStep ? "ابدأ" : "التالي") {
                    if isLastStep {
                        finish()
                    } else {
                        stepIndex += 1
                    }
                }
                .font(.headline)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .shadow(radius: 12)
    }

    private func finish() {
        RafiSignAppsTour.markDone()
        onFinish()
    }
}
