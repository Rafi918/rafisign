//
//  RafiSignRenewal.swift
//  RafiSign 2.5.0 (Wave E) — batch-3 B3-7: renewal from the MAIN
//  interface, with the LocalDevVPN round-trip.
//
//  The «جدّد الشهادة هسه» button lives on the apps-list header, by
//  the certificate-days line (B3-5's pill). One tap runs the whole
//  flow in RafiSign's own UI:
//
//  1. Tunnel up (RafiSignTunnelCheck.verifyTunnel — the deciding
//     probe the install sheet's gate uses: the 10.7.x interface
//     scan, own or peer address, with the engine's live UDP echo
//     as the decider when interfaces say nothing) → the refresh runs
//     in place through RafiSignHealth.attemptRefresh, and the
//     VERIFIED result (true expiry moved / verified stamp landed)
//     is what the UI reports — never the intent's completion alone.
//  2. Tunnel down → a pending-renewal flag is planted (timestamped,
//     consumed once, time-boxed to 15 minutes) and the W2 guidance
//     shows in place. When the app returns to the foreground AND
//     the tunnel reads up, the pending renewal CONTINUES on its
//     own — the student never hunts for the next step. Opening
//     LocalDevVPN is the student's tap: iOS gives no app a way to
//     open another app without a URL scheme, and no scheme for
//     LocalDevVPN is verifiable from source, so none is invented —
//     the spec's own fallback (the guide's exact-label route with
//     return detection) is what ships.
//
//  Discipline carried over, untouched: it is a MANUAL attempt
//  (budgeted: false — the repair screen's «جدّد هسه» precedent),
//  and attemptRefresh never signs in and never retries auth, so
//  the sign-in-once rules and the H2 budget are exactly as strong
//  as before this file existed.
//
//  2.6.2 reverses ONE clause of the old discipline, deliberately
//  and on device evidence: "SideStore's guest UI is never
//  entered" is gone. The in-process intent path renewed only
//  the host app (Rafi's report + A/B test, 2026-12-07); the
//  refresh now runs inside the fully launched SideStore guest
//  as its own manual full-refresh operation — see
//  RafiSignGuestRefresh.swift for the full analysis. What this
//  file's flow sees is unchanged in shape: attemptRefresh still
//  returns the outcome, and .pendingVerification (the guest is
//  open, the verdict lands at the next launch) is now the
//  outcome every successful handover produces.
//

import Foundation
import SwiftUI

final class RafiSignRenewalController: ObservableObject {
    static let shared = RafiSignRenewalController()

    enum Phase: Equatable {
        case idle
        case working
        case tunnelDown        // pending flag planted; guidance showing
        case done(String)      // verified result, plain Arabic
        case failed(String)    // honest failure, plain Arabic
        // 2.5.7 (audit-257): the intent completed cleanly but the
        // verdict is deferred to the next launch — neither success
        // nor failure has happened yet, and the UI says exactly that.
        case awaitingVerification(String)
    }

    @Published var phase: Phase = .idle

    private static let pendingKey = "RafiSignPendingRenewal"
    /// The round-trip's time box: a pending renewal older than this
    /// is a forgotten trip, not a continuation.
    static let pendingTimeBox: TimeInterval = 15 * 60

    private init() {}

    // MARK: The button

    /// One tap from the main interface. Exactly one refresh attempt
    /// per tap — no loop, no retry.
    func startRenewal(apps: [LCAppModel]) {
        switch phase {
        case .working: return
        default: break
        }
        // The deciding probe, evaluated at the tap — interface OR
        // the live echo (RafiSignTunnelCheck.verifyTunnel), never
        // a cached verdict. .working covers the probe (bounded:
        // the echo's 0.6 s × 2 + 0.3 s gap, and only when the
        // interface leg sees nothing) as well as the refresh, so
        // a second tap during either is ignored exactly as before.
        phase = .working
        RafiSignTunnelCheck.verifyTunnel { [weak self] up in
            guard let self else { return }
            guard up else {
                self.plantPending()
                self.phase = .tunnelDown
                RafiSignHistory.record(kind: "manual-refresh", outcome: "info",
                                       detail: "main-renewal: tunnel down, pending renewal planted")
                return
            }
            Task { await self.runRefresh(source: "main-renewal", apps: apps) }
        }
    }

    func dismissResult() {
        switch phase {
        case .done, .failed, .tunnelDown, .awaitingVerification:
            phase = .idle
        default:
            break
        }
    }

    // MARK: The round-trip continuation

    private func plantPending() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.pendingKey)
    }

    private static var pendingRequestedAt: Date? {
        let t = UserDefaults.standard.double(forKey: pendingKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    private static func clearPending() {
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }

    /// RafiSign 2.5.1 (giant-audit F-3): a resume probe is in
    /// flight. The pending flag is cleared inside verifyTunnel's
    /// ASYNC completion, so without this guard two foreground
    /// events in quick succession would both pass the pending
    /// check and both probe — and in the interface-down/echo-up
    /// case both completions would run the refresh funnel. Set
    /// before the probe, cleared in its completion; a second
    /// call while set returns immediately. (verifyTunnel's
    /// completion always lands on the main queue, like the
    /// observer that calls in here.)
    private static var resumeProbeInFlight = false

    /// Called on every foreground return (observer below) and once
    /// from the launch pass (the app may have been killed while the
    /// student was in LocalDevVPN). Consumed ONCE: the flag is
    /// cleared before the refresh runs, whatever its outcome — a
    /// failed continuation never retries itself; the button is
    /// still there for a deliberate second tap.
    static func resumePendingIfNeeded() {
        guard let requestedAt = pendingRequestedAt else {
            // Nothing pending — but a .tunnelDown warning may
            // still be on screen from an earlier tap (the sticky
            // phase, RC2): a passed foreground re-probe clears it,
            // so the warning never outlives the outage.
            unstickTunnelDownPhaseIfUp()
            return
        }
        guard Date().timeIntervalSince(requestedAt) < pendingTimeBox else {
            clearPending()
            RafiSignHistory.record(kind: "manual-refresh", outcome: "info",
                                   detail: "main-renewal: pending renewal expired past its time box, dropped")
            return
        }
        // The deciding probe again, at the moment of return:
        // interface OR the live echo. One probe at a time (F-3).
        guard !resumeProbeInFlight else { return }
        resumeProbeInFlight = true
        RafiSignTunnelCheck.verifyTunnel { up in
            resumeProbeInFlight = false
            guard up else { return } // still down: the flag waits
            clearPending()
            let apps = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
            Task { @MainActor in
                shared.phase = .working
                await shared.runRefresh(source: "main-renewal-resume", apps: apps)
            }
        }
    }

    /// The sticky phase's release: while a .tunnelDown warning is
    /// showing, a foreground return re-probes (the deciding
    /// probe); a pass clears the phase even with nothing pending.
    /// Runs only while the warning is up, and the echo leg stays
    /// silent whenever the interface leg already proves the
    /// tunnel up — no traffic for a warning that isn't there.
    private static func unstickTunnelDownPhaseIfUp() {
        guard shared.phase == .tunnelDown else { return }
        RafiSignTunnelCheck.verifyTunnel { up in
            guard up, shared.phase == .tunnelDown else { return }
            shared.phase = .idle
            RafiSignHistory.record(kind: "manual-refresh", outcome: "info",
                                   detail: "main-renewal: tunnel reads up on return, stale warning cleared")
        }
    }

    /// The foreground observer, registered once from the app's init.
    /// willEnterForeground is the return signal; scene-level hooks
    /// were deliberately NOT added to AppDelegate (a Wave B file) —
    /// this notification is the same event, observed from our own
    /// layer.
    private static var observerInstalled = false
    static func installForegroundObserver() {
        guard !observerInstalled else { return }
        observerInstalled = true
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                               object: nil, queue: .main) { _ in
            resumePendingIfNeeded()
            // 2.6.2: a shortcut-planted renewal request is also
            // consumed on the warm return — this observer is how
            // the intent's requestToContinueInForeground lands
            // here. (The launch pass consumes it on cold starts.)
            Task { @MainActor in
                _ = RafiSignGuestRefresh.consumeShortcutRequestIfNeeded()
            }
        }
    }

    // MARK: The refresh itself, with its verified verdict

    @MainActor
    private func runRefresh(source: String, apps: [LCAppModel]) async {
        let verifiedBefore = RafiSignHistory.lastVerifiedRefresh
        let outcome = await RafiSignHealth.attemptRefresh(source: source, budgeted: false)
        let report = RafiSignHealth.evaluate(apps: apps)
        let verifiedMoved = (RafiSignHistory.lastVerifiedRefresh ?? .distantPast) > (verifiedBefore ?? .distantPast)
        if verifiedMoved, let days = report.daysRemaining {
            phase = .done("انجددت الشهادة — باقي \(String(format: "%.1f", days)) يوم")
        } else if verifiedMoved {
            phase = .done("انجددت الشهادة")
        } else if RafiSignHealth.hasPendingVerification {
            // 2.5.7 (audit-257): a verification marker is now
            // pending — the host term can only be judged from a
            // later process, so this is NOT a failure. The launch
            // pass delivers the final verdict (history + the
            // verified stamp).
            // 2.6.2: the refresh itself is running inside the
            // SideStore guest the funnel just opened — say so,
            // so the user lets it finish there instead of
            // wondering where the renewal went.
            phase = .awaitingVerification("التجديد شغال داخل سايد ستور — خليه يخلص، والنتيجة تتأكد عند إعادة فتح رافي ساين")
        } else if case .failed(let cls) = outcome {
            // 2.5.8 (audit-258 F4): the classifier's verdict IS the
            // message — the reason and the safe next action, in
            // plain Arabic. Never the bare line again.
            phase = .failed(cls.userReason)
        } else if case .deferredNoTunnel = outcome {
            // Reachable only if the tunnel dropped between the
            // button's verify and the attempt (the button path
            // verifies first, so this is the race, not the norm).
            phase = .failed("الـ VPN مطفي — شغّل LocalDevVPN وجرّب مرة ثانية")
        } else {
            phase = .failed("المحاولة ما انجحت — شوف شاشة الإصلاح")
        }
    }
}
