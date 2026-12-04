//
//  RafiSignStandaloneLedger.swift
//  RafiSign 2.5.0 — Wave C (canonical install system).
//  2.5.3 — handoff-honesty rework (fix253): see "State model".
//
//  The host-side record of REAL (standalone) installs: apps the
//  canonical install sheet sent to the device's home screen through
//  the embedded installer. Apple's free-account quota is 3 apps;
//  RafiSign itself holds one slot permanently, so the quota counter
//  the sheet shows («التطبيقات الحقيقية: مستعمل N من 3») is
//  N = 1 (self) + CONFIRMED ledger count.
//
//  State model (2.5.3): a handoff is not an install. record() —
//  called at packaging/apply time, BEFORE the fire-and-forget
//  installer launch — writes the entry as PENDING, and the handoff
//  history line says "handed-off-pending", never "ok". An entry
//  becomes CONFIRMED only when reconcile() verifies with the
//  system — LSApplicationWorkspace's applicationIsInstalled:, the
//  same private workspace LCSharedUtils and the share extension
//  already drive — that the bundle ID is actually installed as a
//  real app. reconcile() runs at app launch and whenever the guest
//  panel opens:
//    pending   + installed          → confirmed
//    pending   + not installed, handed off in an earlier session
//                                   → pruned (a counted attempt
//                                     whose install never landed —
//                                     the 2.5.1 phantom-YouTube case)
//    confirmed + no longer installed → pruned (deleted outside)
//  Only CONFIRMED entries may be presented as «مثبّت كتطبيق
//  حقيقي». Against the quota, confirmed entries count — and,
//  since 2.5.4 (audit-254 F3), so do pending entries handed off
//  during the CURRENT session: their installs may still land, so
//  the room they will take is already spoken for. Pending
//  entries from earlier sessions hold no slot (their installs
//  had a full session to land; until reconcile confirms one it
//  is not counted — the phantom case is unchanged).
//
//  Migration: entries written before 2.5.3 carry no state field
//  and load as PENDING, so the first reconcile after the update
//  confirms the real ones and cleans the phantoms automatically.
//  The manual «شيل» removal in the apps list's real-apps section
//  (RafiSignRealAppsSection in RafiSignHomeViews.swift) stays
//  available for every entry, whatever its state.
//

import Foundation
import UIKit

enum RafiSignStandaloneLedger {
    static let key = "RafiSignStandaloneLedger"
    /// Apple's free-account ceiling, RafiSign itself included.
    static let quota = 3

    /// Verification state of one ledger entry. `.pending` is the
    /// handoff receipt; `.confirmed` is the install receipt — the
    /// system itself said the bundle ID is on the home screen.
    enum State: String {
        case pending
        case confirmed
    }

    struct Entry: Identifiable {
        var bundleID: String
        var name: String
        var installedAt: Date
        var state: State
        var id: String { bundleID }

        var dict: [String: Any] {
            ["bundleID": bundleID, "name": name,
             "installedAt": installedAt.timeIntervalSince1970,
             "state": state.rawValue]
        }

        init(bundleID: String, name: String, installedAt: Date, state: State = .pending) {
            self.bundleID = bundleID; self.name = name
            self.installedAt = installedAt; self.state = state
        }

        init?(dict: [String: Any]) {
            guard let bundleID = dict["bundleID"] as? String,
                  let name = dict["name"] as? String,
                  let at = dict["installedAt"] as? TimeInterval else { return nil }
            self.bundleID = bundleID; self.name = name
            self.installedAt = Date(timeIntervalSince1970: at)
            // Pre-2.5.3 entries have no state: they were written
            // at handoff and never verified, so PENDING is the
            // only honest reading (migration rule, fix253 §4).
            self.state = (dict["state"] as? String).flatMap(State.init(rawValue:)) ?? .pending
        }
    }

    static func entries() -> [Entry] {
        let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        return raw.compactMap(Entry.init(dict:))
    }

    static func confirmedEntries() -> [Entry] {
        entries().filter { $0.state == .confirmed }
    }

    static func pendingEntries() -> [Entry] {
        entries().filter { $0.state == .pending }
    }

    private static func save(_ all: [Entry]) {
        UserDefaults.standard.set(all.map(\.dict), forKey: key)
    }

    /// Slots used against Apple's quota: RafiSign itself always
    /// holds the first one (F0's hard pin states the same fact for
    /// routing; this is the quota side of it). CONFIRMED installs
    /// hold a slot. So do PENDING handoffs made during THIS
    /// session (2.5.4, audit-254 F3): a this-session handoff may
    /// still land, so while it is in flight the room it will take
    /// is already spoken for. Counting it is what stops two or
    /// three same-session conversions from sailing past the quota
    /// gate together and failing silently inside the installer —
    /// the counter must never promise room Apple will refuse.
    /// The same term covers the install-over case: re-recording a
    /// confirmed app returns it to pending with a refreshed
    /// (this-session) date, so its still-installed copy keeps
    /// holding its slot while the new install is in flight
    /// instead of freeing a phantom slot for a different app.
    /// A pending entry from an EARLIER session still holds no
    /// slot: its install had a full session to land, so until
    /// reconcile confirms it, it is not counted.
    static var usedSlots: Int {
        1 + confirmedEntries().count
            + pendingEntries().filter { $0.installedAt >= sessionStart }.count
    }
    static var remainingSlots: Int { max(0, quota - usedSlots) }
    static var isFull: Bool { remainingSlots == 0 }

    static func contains(bundleID: String) -> Bool {
        entries().contains { $0.bundleID == bundleID }
    }

    static func entry(for bundleID: String) -> Entry? {
        entries().first { $0.bundleID == bundleID }
    }

    static func state(for bundleID: String) -> State? {
        entry(for: bundleID)?.state
    }

    static func isConfirmed(bundleID: String) -> Bool {
        state(for: bundleID) == .confirmed
    }

    /// Records a handoff at packaging/apply time. The entry is
    /// written PENDING: the installer has not run yet, and its
    /// result is never reported back, so nothing stronger may be
    /// claimed here. Re-recording the same bundle ID is the
    /// retry/install-over case: the entry is refreshed (name/date)
    /// and returns to PENDING until reconcile() verifies the new
    /// handoff — never duplicated, since Apple will not hold two
    /// copies of one bundle ID and neither will the ledger.
    static func record(bundleID: String, name: String, icon: UIImage?) {
        var all = entries()
        all.removeAll { $0.bundleID == bundleID }
        all.append(Entry(bundleID: bundleID, name: name, installedAt: Date(), state: .pending))
        save(all)
        if let icon, let data = icon.pngData() {
            try? data.write(to: iconURL(for: bundleID), options: .atomic)
        }
    }

    static func remove(bundleID: String) {
        let all = entries().filter { $0.bundleID != bundleID }
        save(all)
        try? FileManager.default.removeItem(at: iconURL(for: bundleID))
    }

    static func icon(for bundleID: String) -> UIImage? {
        guard let data = try? Data(contentsOf: iconURL(for: bundleID)) else { return nil }
        return UIImage(data: data)
    }

    private static func iconURL(for bundleID: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RafiSignStandaloneIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = bundleID.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return dir.appendingPathComponent(String(safe) + ".png")
    }

    // MARK: - Verification + reconcile (2.5.3)

    /// When this process started, as the ledger sees it. Entries
    /// handed off before this moment belong to an earlier session:
    /// their installs have had a full session to land, so a
    /// not-installed verdict for one of them is final. Entries
    /// handed off during THIS session may still be installing and
    /// are never pruned by this session's reconcile.
    private static let sessionStart = Date()

    /// Asks the system whether a bundle ID is installed as a real
    /// app, through LSApplicationWorkspace — the private workspace
    /// the codebase already trusts (LCSharedUtils.m and
    /// ShareExtension/main.m drive it for launches; the guest
    /// runtime fakes it for guests, but the ledger only ever runs
    /// in the host). Reached through the same NSClassFromString +
    /// IMP seam the standalone sanitizer uses for ZSigner, since
    /// the class is runtime-resolved, never linked. Returns nil
    /// when the channel is unavailable, so callers can tell
    /// "unknown" apart from "not installed" and change nothing.
    private typealias DefaultWorkspaceFunction =
        @convention(c) (AnyObject, Selector) -> AnyObject?
    private typealias ApplicationIsInstalledFunction =
        @convention(c) (AnyObject, Selector, NSString) -> Bool

    static func systemReportsInstalled(_ bundleID: String) -> Bool? {
        let defaultSelector = NSSelectorFromString("defaultWorkspace")
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace"),
              let defaultMethod = class_getClassMethod(workspaceClass, defaultSelector)
        else { return nil }
        let getWorkspace = unsafeBitCast(method_getImplementation(defaultMethod),
                                         to: DefaultWorkspaceFunction.self)
        guard let workspace = getWorkspace(workspaceClass, defaultSelector) else { return nil }
        let selector = NSSelectorFromString("applicationIsInstalled:")
        guard workspace.responds(to: selector),
              let method = class_getInstanceMethod(object_getClass(workspace), selector)
        else { return nil }
        let isInstalled = unsafeBitCast(method_getImplementation(method),
                                        to: ApplicationIsInstalledFunction.self)
        return isInstalled(workspace, selector, bundleID as NSString)
    }

    /// Brings the ledger in line with what the system says is
    /// actually installed (rules in the header). Runs at app
    /// launch and whenever the guest panel opens. Returns true
    /// when anything changed, so callers can refresh their UI.
    ///
    /// Safety shape: the workspace must first vouch for the one
    /// install that certainly exists — this app itself. If it
    /// cannot see even that, its answers are not trusted this run
    /// and the ledger is left exactly as it was. Likewise, a
    /// channel failure mid-pass aborts the pass with nothing
    /// persisted. Since 2.5.4 (audit-254 F4) every pass — full,
    /// no-op, or aborted — records ONE `reconcile-checked` line
    /// carrying the canary result and the per-entry verdicts (or
    /// the early-exit reason): the 2.5.3 device evidence showed a
    /// first-launch pass that no-oped silently, and a verification
    /// pass that cannot be seen doing nothing is indistinguishable
    /// from one that never ran.
    @discardableResult
    static func reconcile() -> Bool {
        let sessionStart = Self.sessionStart
        let all = entries()
        guard !all.isEmpty else {
            RafiSignHistory.record(kind: "standalone-ledger", outcome: "reconcile-checked",
                                   detail: "canary=skipped (ledger empty); no entries to verify")
            return false
        }
        guard let selfID = Bundle.main.bundleIdentifier else {
            RafiSignHistory.record(kind: "standalone-ledger", outcome: "reconcile-checked",
                                   detail: "canary=unknown (host bundle id unavailable); ledger left unchanged")
            return false
        }
        let canary = systemReportsInstalled(selfID)
        guard let selfInstalled = canary, selfInstalled else {
            RafiSignHistory.record(kind: "standalone-ledger", outcome: "reconcile-checked",
                                   detail: canary == nil
                                       ? "canary=unknown (workspace channel unavailable) for \(selfID); ledger left unchanged"
                                       : "canary=failed (workspace reports the host itself not installed) for \(selfID); ledger left unchanged")
            return false
        }

        var kept: [Entry] = []
        var prunedIDs: [String] = []
        var events: [(outcome: String, bundleID: String)] = []
        var verdicts: [String] = []
        var changed = false

        for entry in all {
            guard let installed = systemReportsInstalled(entry.bundleID) else {
                // Mid-pass channel failure: abort with nothing
                // persisted (the safety shape above) — but the
                // pass, and the verdicts reached before it, are
                // on the record (2.5.4, F4).
                RafiSignHistory.record(kind: "standalone-ledger", outcome: "reconcile-checked",
                                       detail: "canary=ok; aborted at \(entry.bundleID) (channel unknown mid-pass); nothing persisted; verdicts so far: \(verdicts.isEmpty ? "none" : verdicts.joined(separator: "; "))")
                return false
            }
            switch entry.state {
            case .pending where installed:
                var confirmed = entry
                confirmed.state = .confirmed
                kept.append(confirmed)
                events.append((outcome: "confirmed", bundleID: entry.bundleID))
                verdicts.append("\(entry.bundleID): confirmed")
                changed = true
            case .pending where entry.installedAt < sessionStart:
                // Handed off in an earlier session and still not
                // installed: the install never landed. Prune.
                prunedIDs.append(entry.bundleID)
                events.append((outcome: "pruned", bundleID: entry.bundleID))
                verdicts.append("\(entry.bundleID): pruned (pending, not installed, earlier session)")
                changed = true
            case .confirmed where !installed:
                // Was verified installed, now gone: deleted
                // outside RafiSign. Prune.
                prunedIDs.append(entry.bundleID)
                events.append((outcome: "pruned", bundleID: entry.bundleID))
                verdicts.append("\(entry.bundleID): pruned (confirmed, no longer installed)")
                changed = true
            default:
                kept.append(entry)
                verdicts.append(entry.state == .pending
                    ? "\(entry.bundleID): skipped (pending, not installed yet, handed off this session)"
                    : "\(entry.bundleID): skipped (confirmed, still installed)")
            }
        }

        if changed {
            save(kept)
            for bundleID in prunedIDs {
                try? FileManager.default.removeItem(at: iconURL(for: bundleID))
            }
            for event in events {
                RafiSignHistory.record(kind: "standalone-ledger", outcome: event.outcome,
                                       detail: event.bundleID)
            }
        }
        RafiSignHistory.record(kind: "standalone-ledger", outcome: "reconcile-checked",
                               detail: "canary=ok; \(verdicts.joined(separator: "; "))")
        return changed
    }

    /// 2.5.4 (audit-254 F4): the ledger as the diagnostic export
    /// prints it — bundleID, state and installedAt per entry —
    /// so an export shows what the ledger held even when a
    /// reconcile pass no-ops, the gap the 2.5.3 export had (it
    /// printed no standalone state at all).
    static func exportLines() -> [String] {
        let all = entries()
        guard !all.isEmpty else { return ["standalone-ledger: none"] }
        var lines = ["standalone-ledger: \(all.count) entries, used \(usedSlots) of \(quota)"]
        for entry in all {
            lines.append("  standalone \(entry.bundleID): state=\(entry.state.rawValue) installedAt=\(entry.installedAt.ISO8601Format())")
        }
        return lines
    }
}
