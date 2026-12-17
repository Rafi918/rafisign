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
//  2.5.5 (audit-255 A): the 2.5.3 verification premise is RETIRED.
//  The QUERY side of LSApplicationWorkspace is entitlement-gated
//  on modern iOS — a free-team sideloaded host holds none of the
//  private entitlements enumeration requires, so on the 2.5.4
//  device test the workspace reported even THIS APP ITSELF as
//  not installed, the canary aborted every pass, and the ledger
//  froze with entries pending forever (and a reconcile-checked
//  spam line per pass). The workspace's answers are therefore no
//  longer treated as truth per entry. Instead:
//    - Channel health is a persisted tri-state (ok / unavailable,
//      unknown until first measured). The canary — can the
//      workspace see the host itself? — is asked only to classify
//      the CHANNEL, and a health TRANSITION is recorded once,
//      never once per pass.
//    - While the channel is unavailable, reconcile() changes
//      nothing and records nothing; entries stay pending and the
//      UI says so honestly and offers the manual path:
//      «أكّد التثبيت» (confirmManually) marks an entry confirmed
//      on the user's own word — it counts against the quota
//      exactly like a system-confirmed entry — and «شيل» removes
//      it. Manual confirm is also the permanent fallback for any
//      future probe regression.
//    - If the channel ever reports healthy (an entitled context,
//      a future iOS), the 2.5.3 per-entry rules above resume
//      unchanged on that pass.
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
    /// hold a slot. So do ALL PENDING handoffs (2.5.8, audit-258
    /// F7 — the rule below replaces the 2.5.4 this-session-only
    /// term):
    ///
    /// The 2.5.4 rule counted only this-session pendings, on the
    /// theory that an earlier-session pending would be resolved by
    /// reconcile — confirmed if it landed, pruned if it did not.
    /// That theory holds only where the verification channel
    /// works. On a free-team host (this app's entire audience) the
    /// channel is unavailable (2.5.5 canary verdict): reconcile
    /// leaves every entry pending forever, so a standalone that DID
    /// land in an earlier session stopped holding its slot the
    /// moment the app restarted — the choice card then promised a
    /// free slot Apple would refuse at the portal. The counter
    /// must never promise room Apple will refuse, so pending now
    /// counts in EVERY session: the fail direction is toward FULL.
    /// A handoff whose install truly never landed holds its slot
    /// until the user removes the entry in the ledger manager
    /// («حذف من القائمة») or confirms it («أكّد التثبيت») — both
    /// paths already exist, and an honest "full" the user can act
    /// on beats a phantom "free" that fails inside the installer.
    /// The install-over case is covered by the same term:
    /// re-recording a confirmed app returns it to pending, and its
    /// still-installed copy keeps holding its slot while the new
    /// install is in flight.
    /// 2.6.2 (device-proven defect, 2026-12-07): bundle IDs that
    /// name THIS app itself — the host's own identity and the
    /// identities of its built-in components. The formula's +1
    /// IS the host's slot; an entry recorded under one of these
    /// IDs (a self-update handoff, a component handed off as if
    /// it were a separate app) presents the same single slot a
    /// second time and inflates the counter past the number of
    /// apps actually installed — on Rafi's device the picker
    /// read «مستعمل 5 من 3» while exactly three standalone apps
    /// existed (the host, RafiPanel, YouTube), the other two
    /// counted IDs being a second RafiSign identity and the
    /// embedded SideStore's own ID in the account's registry.
    /// Such entries are excluded at COUNT time (existing
    /// devices heal with no migration) and refused at RECORD
    /// time (no new ones are written).
    static var selfIdentities: Set<String> {
        var ids: Set<String> = ["com.kdt.livecontainer", "com.SideStore.SideStore"]
        if let own = Bundle.main.bundleIdentifier { ids.insert(own) }
        return ids
    }

    static func isSelfIdentity(_ bundleID: String) -> Bool {
        selfIdentities.contains(bundleID)
    }

    static var usedSlots: Int {
        1 + entries().filter { !isSelfIdentity($0.bundleID) }.count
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
        // 2.6.2: never record this app itself or one of its
        // built-in components as a standalone entry — the
        // host's slot is the formula's +1, and a self entry
        // would count that one slot twice (see selfIdentities).
        guard !isSelfIdentity(bundleID) else { return }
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

    /// 2.5.5 (audit-255 A): the user's own confirmation that a
    /// handed-off install landed — the manual path the UI offers
    /// while the verification channel is unavailable (and the
    /// permanent fallback if a future probe regresses). A
    /// manually confirmed entry is `.confirmed`: it presents as
    /// a real install and counts against the quota exactly like
    /// a system-confirmed one (usedSlots needs no change).
    static func confirmManually(bundleID: String) {
        var all = entries()
        guard let index = all.firstIndex(where: { $0.bundleID == bundleID }),
              all[index].state == .pending else { return }
        all[index].state = .confirmed
        save(all)
        RafiSignHistory.record(kind: "standalone-ledger", outcome: "confirmed-manual",
                               detail: bundleID)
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

    // MARK: - Verification channel health (2.5.5, audit-255 A)

    /// Whether the LSApplicationWorkspace query channel can be
    /// trusted AT ALL from this process, as last measured by the
    /// reconcile canary. Persisted across launches; nil until the
    /// first reconcile with a non-empty ledger measures it.
    enum ChannelHealth: String {
        case ok
        case unavailable
    }

    private static let channelHealthKey = "RafiSignStandaloneChannelHealth"

    static var channelHealth: ChannelHealth? {
        UserDefaults.standard.string(forKey: channelHealthKey)
            .flatMap(ChannelHealth.init(rawValue:))
    }

    private static func setChannelHealth(_ health: ChannelHealth) {
        UserDefaults.standard.set(health.rawValue, forKey: channelHealthKey)
    }

    // MARK: - Verification + reconcile (2.5.3; channel model 2.5.5)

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
    /// 2.5.5 (audit-255 A): this answer is NO LONGER ledger truth.
    /// The query side of the workspace is entitlement-gated for a
    /// sideloaded caller (audit A), so reconcile() uses it only
    /// as a canary — can it see the host itself? — to classify
    /// the channel, and consults it per entry only on a pass
    /// where the canary vouched for the channel.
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
    /// 2.5.5 (audit-255 A) shape: the workspace must first vouch
    /// for the one install that certainly exists — this app
    /// itself. That canary now classifies the CHANNEL rather than
    /// gating the pass: if the workspace cannot see even the
    /// host, the channel is marked unavailable (recorded ONCE per
    /// health transition — the 2.5.4 design recorded a
    /// reconcile-checked line on EVERY pass, five identical
    /// canary failures in ~2 minutes on device), the ledger is
    /// left exactly as it was, and entries wait for the manual
    /// path. Only a pass whose canary vouches for the channel
    /// consults the workspace per entry; a channel failure
    /// mid-pass still aborts with nothing persisted.
    @discardableResult
    static func reconcile() -> Bool {
        let sessionStart = Self.sessionStart
        let all = entries()
        guard !all.isEmpty else {
            // Nothing to verify: no canary is spent and nothing is
            // recorded (2.5.5 — the 2.5.4 empty-ledger line was
            // part of the per-pass spam family audit A retires).
            return false
        }
        guard let selfID = Bundle.main.bundleIdentifier else {
            if channelHealth != .unavailable {
                setChannelHealth(.unavailable)
                RafiSignHistory.record(kind: "standalone-ledger", outcome: "channel-unavailable",
                                       detail: "verification channel unavailable (host bundle id unavailable); entries stay pending — automatic confirmation is off, manual «أكّد التثبيت» is the path")
            }
            return false
        }
        let canary = systemReportsInstalled(selfID)
        guard let selfInstalled = canary, selfInstalled else {
            if channelHealth != .unavailable {
                setChannelHealth(.unavailable)
                RafiSignHistory.record(kind: "standalone-ledger", outcome: "channel-unavailable",
                                       detail: canary == nil
                                           ? "verification channel unavailable (workspace channel unreachable) for \(selfID); entries stay pending — automatic confirmation is off, manual «أكّد التثبيت» is the path"
                                           : "verification channel unavailable (workspace reports the host itself not installed) for \(selfID); entries stay pending — automatic confirmation is off, manual «أكّد التثبيت» is the path")
            }
            return false
        }
        if channelHealth != .ok {
            setChannelHealth(.ok)
            RafiSignHistory.record(kind: "standalone-ledger", outcome: "channel-ok",
                                   detail: "verification channel healthy for \(selfID); automatic reconcile resumed")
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
            // 2.5.5: the summary line is recorded when the pass
            // CHANGED something (or transitioned the channel,
            // recorded above) — a steady-state no-op pass on a
            // healthy channel records nothing, per audit A's
            // once-per-transition rule.
            RafiSignHistory.record(kind: "standalone-ledger", outcome: "reconcile-checked",
                                   detail: "canary=ok; \(verdicts.joined(separator: "; "))")
        }
        return changed
    }

    /// 2.6.6 quota unification (fix-all): match the ledger
    /// against SideStore's ACTIVE app snapshot. An entry absent
    /// from the active set, handed off in an earlier session and
    /// not recent, is a deleted app still holding a slot (the
    /// verification channel is unavailable on free-team hosts,
    /// so reconcile() could never prune it) — remove it and say
    /// why. An entry present in the active set is confirmed.
    /// Recent / this-session entries are never touched: their
    /// install may still be landing. Returns human lines.
    static func reconcileAgainstActiveSnapshot(_ activeIDs: Set<String>) -> [String] {
        func matches(_ bundleID: String) -> Bool {
            activeIDs.contains { $0 == bundleID || $0.hasPrefix(bundleID + ".") || bundleID.hasPrefix($0 + ".") }
        }
        let before = usedSlots
        RafiSignLog.line("quota reconcile: before used=\(before)/\(quota) entries=\(entries().map { "\($0.name)[\($0.bundleID)]" }.joined(separator: "; ")) active=\(activeIDs.sorted().joined(separator: "; "))")
        var lines: [String] = []
        for entry in entries() {
            if isSelfIdentity(entry.bundleID) { continue }
            if matches(entry.bundleID) {
                if entry.state == .pending {
                    confirmManually(bundleID: entry.bundleID)
                    lines.append("الحصّة: «\(entry.name)» موجود بالنشطة — تأكد بالسجل")
                    RafiSignLog.line("quota reconcile: confirmed \(entry.bundleID) (present in active snapshot)")
                }
                continue
            }
            let age = Date().timeIntervalSince(entry.installedAt)
            if entry.installedAt < sessionStart && age > 3600 {
                remove(bundleID: entry.bundleID)
                lines.append("الحصّة: شلنا «\(entry.name)» من السجل — مو موجود بالتطبيقات النشطة (محذوف)")
                RafiSignLog.line("quota reconcile: removed \(entry.bundleID) reason=absent-from-active-snapshot ageHours=\(String(format: "%.1f", age / 3600))")
                RafiSignHistory.record(kind: "standalone-ledger", outcome: "pruned-active-snapshot",
                                       detail: "\(entry.bundleID): absent from SideStore active snapshot, earlier session")
            } else {
                lines.append("الحصّة: «\(entry.name)» مو بالنشطة بعد — إدخال حديث، ما لمسناه")
                RafiSignLog.line("quota reconcile: kept recent \(entry.bundleID) ageMinutes=\(String(format: "%.0f", age / 60))")
            }
        }
        RafiSignLog.line("quota reconcile: after used=\(usedSlots)/\(quota) remaining=\(remainingSlots)")
        return lines
    }

    /// 2.5.4 (audit-254 F4): the ledger as the diagnostic export
    /// prints it — bundleID, state and installedAt per entry —
    /// so an export shows what the ledger held even when a
    /// reconcile pass no-ops, the gap the 2.5.3 export had (it
    /// printed no standalone state at all).
    static func exportLines() -> [String] {
        let all = entries()
        // 2.5.5 (audit-255 A): the channel health rides the export
        // too — it is the fact that decides whether "pending" can
        // ever resolve itself on this device.
        var lines = ["standalone-channel: \(channelHealth?.rawValue ?? "unknown")"]
        guard !all.isEmpty else { lines.append("standalone-ledger: none"); return lines }
        lines.append("standalone-ledger: \(all.count) entries, used \(usedSlots) of \(quota)")
        for entry in all {
            lines.append("  standalone \(entry.bundleID): state=\(entry.state.rawValue) installedAt=\(entry.installedAt.ISO8601Format())")
        }
        return lines
    }
}
