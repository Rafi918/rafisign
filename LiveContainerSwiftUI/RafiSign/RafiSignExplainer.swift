//
//  RafiSignExplainer.swift
//  RafiSign 2.5.1 (W7) — the first-run explanation sequence
//  (rafisign-guides-design.md §2): seven cards that teach the
//  three nouns every later screen uses (guest, quota,
//  certificate) and the two expectations (sign-in once, two
//  manual chores), then hand off to the existing setup checklist
//  — the checklist stays the doing surface, unchanged.
//
//  Shown automatically ONCE, on the first plain entry, before the
//  apps tour (the two never stack; a deep-link/share launch wins
//  over it exactly as it wins over the tour). Skipping stamps
//  RafiSignExplainerDone.v1 — the TEACHING state only: it never
//  touches the checklist's RafiSignOnboardingCompleted.v1, which
//  still completes only via its readiness proof (design §2.4).
//
//  Copy is the design's §2.2 verbatim; every quoted label was
//  verified byte-for-byte at its render site (see the W7 label
//  check). Palette: warm ivory, palm green, fired clay for the
//  one warning card (N6) — the product palette, no navy/gold.
//

import SwiftUI

enum RafiSignExplainer {
    static let doneKey = "RafiSignExplainerDone.v1"
    static let replayNotification = Notification.Name("RafiSignExplainerReplay")

    static var isDone: Bool { UserDefaults.standard.bool(forKey: doneKey) }

    static func markDone() {
        UserDefaults.standard.set(true, forKey: doneKey)
    }

    /// The guides view's «إعادة شرح البداية» row (§4.3): clear the
    /// one-time flag and tell the apps list (if it is alive) to
    /// offer the explainer right away — the tour's requestReplay
    /// pattern, mirrored. Clears the teaching key only.
    static func requestReplay() {
        UserDefaults.standard.removeObject(forKey: doneKey)
        NotificationCenter.default.post(name: replayNotification, object: nil)
    }
}

// MARK: - Palette (design §2.1)

private extension Color {
    static let rafiIvory = Color(red: 1.0, green: 0.980, blue: 0.941)   // #FFFAF0
    static let rafiPalm = Color(red: 0.055, green: 0.302, blue: 0.180)  // #0E4D2E
    static let rafiClay = Color(red: 0.710, green: 0.314, blue: 0.165)  // #B5502A
}

// MARK: - The pager

struct RafiSignExplainerView: View {
    /// Skip (any card) — dismiss only; the checklist is NOT opened.
    var onFinish: () -> Void
    /// N7's «ابدأ الإعداد» — dismiss and open the setup checklist.
    var onStartSetup: () -> Void

    @State private var index = 0

    private struct Card {
        let icon: String
        let title: String
        let body: String
        /// A quoted control label that must stand alone on its
        /// own line (N4's renewal button) — never embedded
        /// mid-sentence.
        var standaloneLine: String? = nil
        var isWarning: Bool = false
    }

    private let cards: [Card] = [
        Card(icon: "hand.wave.fill",
             title: "أهلاً بيك في رافي ساين",
             body: "هذا التطبيق يثبّت تطبيقات على جهازك ويوقّعها بحسابك انت — بدون حاسبة، وبدون ما تطلع من جهازك. الشرح هذا قصير، ويوريك كلشي تحتاجه قبل ما تبدي."),
        Card(icon: "square.stack.3d.up.fill",
             title: "تطبيقاتك تعيش هنا",
             body: "أغلب التطبيقات تثبّتها «داخل رافي ساين» — تشتغل من قائمة «تطبيقاتي» مثل أي تطبيق طبيعي، وما تاخذ من حصّة جهازك شي. تفتحها من تبويب «التطبيقات» أسفل الشاشة."),
        Card(icon: "square.grid.2x2.fill",
             title: "وعندك ٣ خانات لتطبيقات حقيقية",
             body: "إذا تريد تطبيق ينزل على شاشتك الرئيسية باسمه وصورته الأصلية، تكدر تثبّته «تطبيق حقيقي». أبل تسمح بـ٣ تطبيقات بس بحسابك المجاني — ورافي ساين نفسه ياخذ وحدة منها. من تثبّت أي تطبيق، رافي ساين يسألك وين يعيش، ويوريك شكد باقي من الحصّة قبل ما تختار."),
        Card(icon: "checkmark.shield.fill",
             title: "الشهادة — أهم شي تفهمه",
             body: "كل تطبيق مثبّت يشتغل بشهادة تعيش ٧ أيام. قبل ما تخلص، رافي ساين يجدّدها وحدُه من تفتحه، وتبين حالتك دائماً فوك قائمة تطبيقاتك: «الشهادة: باقي … يوم». وإذا تريد تجدّد بإيدك بأي وقت، الزر جدامك بنفس القائمة:",
             standaloneLine: "جدّد الشهادة هسه"),
        Card(icon: "person.crop.circle.badge.checkmark",
             title: "تسجّل دخولك مرة وحدة بس",
             body: "بخطوات الإعداد راح تسجّل دخولك بحساب أبل مالتك العادي — مرة وحدة بس، ورافي ساين يحفظ الجلسة ويجدّد منها. ما تحتاج حساب ثاني، ولا ترجع تسجّل كل مرة."),
        Card(icon: "exclamationmark.triangle.fill",
             title: "شغلتين بس انت تكدر تسويهن",
             body: "أكو خطوات النظام ما يسمح لأي تطبيق يسويها عنك: توافق على اتصال الـVPN، وتسوّي أتمتتين بالتطبيق مال الاختصارات حتى يصير التجديد وانت نايم. خطوات الإعداد الجاية توريك كل وحدة بمكانها — دقيقتين وتخلص.",
             isWarning: true),
        Card(icon: "questionmark.circle.fill",
             title: "وإذا احتجت شرح بأي وقت",
             body: "من تبويب «الإعدادات» اضغط «دليل البداية والإصلاح» — تلقى قسم «شلون أسوي…؟» يوريك خطوة بخطوة شلون تسوي أي شي، وقسم «إصلاح» يصلّح أغلب المشاكل بضغطة وحدة."),
    ]

    private var isLast: Bool { index == cards.count - 1 }

    var body: some View {
        ZStack {
            Color.rafiIvory
                .ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer()
                cardView(cards[index])
                Spacer()
                buttons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
        .environment(\.colorScheme, .light)
    }

    private func cardView(_ card: Card) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: card.icon)
                    .font(.title2)
                    .foregroundStyle(card.isWarning ? Color.rafiClay : Color.rafiPalm)
                Text(card.title)
                    .font(.title3.bold())
                Spacer()
                Text("خطوة \(index + 1) من \(cards.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(card.body)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if let standaloneLine = card.standaloneLine {
                Text(standaloneLine)
                    .font(.body.bold())
                    .foregroundStyle(Color.rafiPalm)
            }
        }
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(card.isWarning ? Color.rafiClay : Color.rafiPalm.opacity(0.25),
                        lineWidth: card.isWarning ? 1.5 : 1)
        )
        .shadow(radius: 12)
    }

    private var buttons: some View {
        VStack(spacing: 14) {
            Button {
                if isLast {
                    startSetup()
                } else {
                    index += 1
                }
            } label: {
                Text(isLast ? "ابدأ الإعداد" : "التالي")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .background(Color.rafiPalm)
            .foregroundStyle(Color.rafiIvory)
            .cornerRadius(14)

            Button("تخطي الشرح كاملاً") { skip() }
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func skip() {
        RafiSignExplainer.markDone()
        onFinish()
    }

    private func startSetup() {
        RafiSignExplainer.markDone()
        onStartSetup()
    }
}
