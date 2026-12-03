//
//  RafiSignRenewal.swift
//  RafiSign 2.5.0 (Wave E) — batch-3 B3-7: renewal from the MAIN
//  interface, with the LocalDevVPN round-trip.
//
//  The «جدّد الشهادة هسه» button lives on the apps-list header, by
//  the certificate-days line (B3-5's pill). One tap runs the whole
//  flow in RafiSign's own UI:
//
//  1. Tunnel up (RafiSignTunnelCheck — the same 10.7.0.x interface
//     signal the install sheet's precheck uses) → the refresh runs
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
//  Discipline carried over, untouched: the refresh is the embedded
//  SideStoreCore machinery driven in-process (SideStore's guest UI
//  is never entered), it is a MANUAL attempt (budgeted: false — the
//  repair screen's «جدّد هسه» precedent), and attemptRefresh never
//  signs in and never retries auth, so the sign-in-once rules and
//  the H2 budget are exactly as strong as before this file existed.
//

import Foundation
import SwiftUI

final class RafiSignRenewalController: ObservableObject {
    static let shared = RafiSignRenewalController()

    enum Phase {
        case idle
        case working
        case tunnelDown        // pending flag planted; guidance showing
        case done(String)      // verified result, plain Arabic
        case failed(String)    // honest failure, plain Arabic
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
        guard RafiSignTunnelCheck.isTunnelUp() else {
            plantPending()
            phase = .tunnelDown
            RafiSignHistory.record(kind: "manual-refresh", outcome: "info",
                                   detail: "main-renewal: tunnel down, pending renewal planted")
            return
        }
        phase = .working
        Task { await runRefresh(source: "main-renewal", apps: apps) }
    }

    func dismissResult() {
        switch phase {
        case .done, .failed, .tunnelDown:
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

    /// Called on every foreground return (observer below) and once
    /// from the launch pass (the app may have been killed while the
    /// student was in LocalDevVPN). Consumed ONCE: the flag is
    /// cleared before the refresh runs, whatever its outcome — a
    /// failed continuation never retries itself; the button is
    /// still there for a deliberate second tap.
    static func resumePendingIfNeeded() {
        guard let requestedAt = pendingRequestedAt else { return }
        guard Date().timeIntervalSince(requestedAt) < pendingTimeBox else {
            clearPending()
            RafiSignHistory.record(kind: "manual-refresh", outcome: "info",
                                   detail: "main-renewal: pending renewal expired past its time box, dropped")
            return
        }
        guard RafiSignTunnelCheck.isTunnelUp() else { return } // still down: the flag waits
        clearPending()
        let apps = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
        Task { @MainActor in
            shared.phase = .working
            await shared.runRefresh(source: "main-renewal-resume", apps: apps)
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
        }
    }

    // MARK: The refresh itself, with its verified verdict

    @MainActor
    private func runRefresh(source: String, apps: [LCAppModel]) async {
        let verifiedBefore = RafiSignHistory.lastVerifiedRefresh
        await RafiSignHealth.attemptRefresh(source: source, budgeted: false)
        let report = RafiSignHealth.evaluate(apps: apps)
        let verifiedMoved = (RafiSignHistory.lastVerifiedRefresh ?? .distantPast) > (verifiedBefore ?? .distantPast)
        if verifiedMoved, let days = report.daysRemaining {
            phase = .done("انجددت الشهادة — باقي \(String(format: "%.1f", days)) يوم")
        } else if verifiedMoved {
            phase = .done("انجددت الشهادة")
        } else {
            phase = .failed("المحاولة ما انجحت — شوف شاشة الإصلاح")
        }
    }
}
