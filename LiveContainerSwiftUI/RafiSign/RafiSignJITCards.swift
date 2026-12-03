//
//  RafiSignJITCards.swift
//  RafiSign 2.5.1 (W7) — the five just-in-time explanation cards
//  (rafisign-guides-design.md §4).
//
//  A JIT card is a small bottom card in the apps tour's visual
//  language. It appears BEFORE the action it explains, carries
//  «فهمت» (continue) and «لا تظهر مرة ثانية» (per-card opt-out),
//  and never takes more than one tap to dismiss.
//
//  THE NEVER-BLOCK GUARANTEE (§4.2): a card is an overlay only —
//  it never sits in the code path of the action it explains. The
//  two hooks that defer anything at all (J1's catalog tap, J3's
//  real-app row) defer by the user's own tap on the card, and
//  both are one-time: once the card is seen, the hook is a no-op
//  forever. Renewal specifically: «جدّد الشهادة هسه»
//  (RafiSignHomeViews) and «جدّد هسه» (RafiSignRepairView) fire
//  their flows directly — no card is ever presented from those
//  handlers; they only set this session's suppression flag, and
//  J4 is suppressed for the rest of the session once a renewal
//  has been attempted from either door.
//
//  One card at a time: an offer made while a card is up is
//  DROPPED, not queued (§4.2). A card is also never offered over
//  the install sheet while it is running — J2/J3 are offered by
//  the sheet itself, from inside it, before its stages move.
//

import Combine
import SwiftUI

// MARK: - Card identities, keys, copy (§4.1, §4.3)

enum RafiSignJITCardID: String, CaseIterable {
    case j1Catalog
    case j2ShareImport
    case j3RealChoice
    case j4CertExpiring
    case j5Pairing

    /// The one-time stamp (§4.3). Both buttons stamp it — "seen"
    /// is the fact; the opt-out wording exists so the user feels
    /// the choice. The real control is the guides view's
    /// «إعادة إظهار الشروحات» reset row.
    var defaultsKey: String {
        switch self {
        case .j1Catalog: return "RafiSignJIT.j1Catalog.v1"
        case .j2ShareImport: return "RafiSignJIT.j2ShareImport.v1"
        case .j3RealChoice: return "RafiSignJIT.j3RealChoice.v1"
        case .j4CertExpiring: return "RafiSignJIT.j4CertExpiring.v1"
        case .j5Pairing: return "RafiSignJIT.j5Pairing.v1"
        }
    }

    var icon: String {
        switch self {
        case .j1Catalog: return "square.and.arrow.down"
        case .j2ShareImport: return "tray.and.arrow.down"
        case .j3RealChoice: return "app.badge"
        case .j4CertExpiring: return "exclamationmark.shield"
        case .j5Pairing: return "link"
        }
    }

    var title: String {
        switch self {
        case .j1Catalog: return "أول تثبيت إلك؟"
        case .j2ShareImport: return "هذا الملف وصل من بره رافي ساين"
        case .j3RealChoice: return "هذا الاختيار يصرف خانة"
        case .j4CertExpiring: return "الشهادة قربت تخلص"
        case .j5Pairing: return "شنو يعني اقتران؟"
        }
    }

    var body: String {
        switch self {
        case .j1Catalog:
            return "راح تمر بثلاث شاشات سريعة: شنو التطبيق، فحص الملف، ووين يعيش. اختار «داخل رافي ساين» إذا ما تريد تصرف خانة من حصّتك."
        case .j2ShareImport:
            return "عادي — هذا هو الطريق الصحيح لتثبيت ملف وصلك من محادثة أو من الملفات. رافي ساين يفحص الملف أول، وبعدها انت تختار وين يعيش."
        case .j3RealChoice:
            return "التطبيق الحقيقي ينزل على شاشتك الرئيسية، بس ياخذ خانة وحدة من ٣ — ورافي ساين ماخذ وحدة أصلاً. إذا التطبيق مو ضروري يكون على الشاشة الرئيسية، «داخل رافي ساين» يشتغل نفسه وبدون ما يصرف خانة. التفاصيل الكاملة بقسم «شلون أسوي…؟»."
        case .j4CertExpiring:
            return "باقي أقل من يومين. التجديد ضغطة وحدة وآمن — ما ينحذف أي تطبيق ولا بيانات. اضغط «جدّد الشهادة هسه» من فوك القائمة وهسه يصير."
        case .j5Pairing:
            return "الاقتران هو ملف صغير يعرّف جهازك لرافي ساين حتى يكدر يوقّع ويجدّد. إذا تلف أو انتهى، التثبيت والتجديد يوكفون — والإصلاح من نفس هاي البطاقة جوه. الشرح الكامل بقسم «شلون أسوي…؟» ← «أصلّح الاقتران»."
        }
    }

    var continueTitle: String {
        switch self {
        case .j1Catalog: return "فهمت — كمّل"
        default: return "فهمت"
        }
    }
}

enum RafiSignJITCards {
    static func isSeen(_ id: RafiSignJITCardID) -> Bool {
        UserDefaults.standard.bool(forKey: id.defaultsKey)
    }

    static func markSeen(_ id: RafiSignJITCardID) {
        UserDefaults.standard.set(true, forKey: id.defaultsKey)
    }

    /// The guides view's «إعادة إظهار الشروحات» row (§4.3): clears
    /// exactly the five JIT keys — never the explainer/tour keys,
    /// never RafiSignOnboardingCompleted.v1, never a seed flag.
    static func resetAll() {
        for id in RafiSignJITCardID.allCases {
            UserDefaults.standard.removeObject(forKey: id.defaultsKey)
        }
    }

    /// J4's trigger (§4.1): the health pill entering the ≤2-day
    /// tier (the ladder's warn/urge/critical — days < 2, not yet
    /// expired) while the user is on the Apps tab. Called from
    /// RafiSignStatusHeader, the pill's own evaluation site, every
    /// time its report lands; the presenter's guards (seen stamp,
    /// one-at-a-time, renewal suppression) make repeat calls
    /// harmless.
    static func considerCertExpiring(report: RafiSignHealthReport) {
        switch report.tier {
        case .warn, .urge, .critical:
            RafiSignJITPresenter.shared.offer(.j4CertExpiring)
        default:
            break
        }
    }
}

// MARK: - Presenter (one at a time, dropped not queued)

final class RafiSignJITPresenter: ObservableObject {
    static let shared = RafiSignJITPresenter()

    @Published private(set) var current: RafiSignJITCardID?
    private var onDismiss: (() -> Void)?

    /// J4's session suppression (§4.2): set by the two renewal
    /// button handlers (flag only — the flows are untouched).
    private var renewalAttemptedThisSession = false

    func noteRenewalAttempted() {
        renewalAttemptedThisSession = true
    }

    /// Offer a card. Returns true when the card is now up (the
    /// caller may defer its action to `onDismiss` — J1/J3 only);
    /// false when the offer was dropped (already seen, another
    /// card up, or J4 suppressed) — in which case the caller
    /// proceeds exactly as if the teaching layer did not exist.
    @discardableResult
    func offer(_ id: RafiSignJITCardID, onDismiss: (() -> Void)? = nil) -> Bool {
        guard current == nil else { return false }
        guard !RafiSignJITCards.isSeen(id) else { return false }
        if id == .j4CertExpiring, renewalAttemptedThisSession { return false }
        current = id
        self.onDismiss = onDismiss
        return true
    }

    /// Both card buttons land here: stamp "seen", drop the card,
    /// then run the deferred action (if any) — the user's own tap
    /// is what completes J1's install / returns J3 to its choice.
    func dismissCurrent() {
        guard let id = current else { return }
        RafiSignJITCards.markSeen(id)
        current = nil
        let action = onDismiss
        onDismiss = nil
        action?()
    }
}

// MARK: - The card overlay (tour visual language)

/// Hosted as an overlay by the surfaces that offer cards: the
/// apps list (J4), the catalog (J1), the install sheet (J2/J3),
/// the repair screen (J5). Renders nothing while no card is up.
struct RafiSignJITCardOverlay: View {
    @ObservedObject private var presenter = RafiSignJITPresenter.shared

    var body: some View {
        if let id = presenter.current {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()

                VStack {
                    Spacer()
                    card(id)
                }
            }
            .transition(.opacity)
        }
    }

    private func card(_ id: RafiSignJITCardID) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: id.icon)
                    .font(.title3)
                Text(id.title)
                    .font(.headline)
                Spacer()
            }
            Text(id.body)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("لا تظهر مرة ثانية") { presenter.dismissCurrent() }
                    .foregroundStyle(.secondary)
                Spacer()
                Button(id.continueTitle) { presenter.dismissCurrent() }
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
}
