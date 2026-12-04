//
//  RafiSignMultitaskCaps.swift
//  RafiSign batch 1 — features-v1 §2.8.8: the multitask caps engine.
//
//  iOS gives no RAM headroom API and jetsam kills without appeal, so
//  the cap is a device-class budget, not a measurement: tiers from
//  hw.memsize, slot accounting (a heavy guest costs 2), a step-down
//  after a presumed-jetsam death, and a user override that always wins.
//  Step-UP recovery (§2.8.8 v1.1, deep-audit M4) lives in
//  beginGeneration(): five consecutive clean generations restore one
//  step of adjustment, never above the seeded 0.
//
//  Death detection, honestly scoped: multitask guests live and die
//  with the host process. The engine keeps an on-stage ledger; when a
//  new host generation starts and the ledger still holds guests, those
//  guests ended without a recorded clean exit — counted as one
//  presumed-jetsam event for the generation (cap -1, floor 1). A host
//  force-quit lands in the same bucket; the spec's floor and the
//  one-per-generation bound keep that imprecision harmless.
//
//  Wave B (round-5 P2): the presumption is now rebuttable. Before
//  any death is recorded, each leftover guest is checked for
//  provable liveness (isProvablyAlive); a guest that answers is
//  reconciled as alive — kept on stage, no death, no step-down.
//  The device-evidenced fabrication this ends: a busy testing
//  session's host restarts ratcheted the adjustment to -24 without
//  a single guest dying of jetsam.
//
//  RafiSign 2.5.1 (W6, tunnel-check diagnosis Appendix B): the
//  presumption is rebuttable a second way, and an app change is no
//  longer priced as jetsam at all. (a) A generation that follows a
//  reinstall / app-version change still records its death EVENT —
//  the counter keeps counting events, history stays honest — but
//  takes no step-down and does not touch the clean streak: the
//  guests' processes ended because the app was replaced, which is
//  not memory evidence. (b) A charged generation whose guests are
//  ALL successfully relaunched (each launch reaching presenter-
//  done) is repaid: the step-down is refunded, the generation
//  counts as clean for streak purposes, and the record says in
//  words that the end was restored, not jetsam. The device state
//  this ends: deaths=28 / adjustment=-28 / effective pinned at the
//  floor after a pure testing day (install-over + relaunches).
//

import Foundation
import SwiftUI

enum RafiSignMultitaskCaps {
    static let heavyFootprintMB = 750 // RAFISIGN_HEAVY_FOOTPRINT_MB

    static let tierCapKey = "RafiSignMultitaskTierCap"
    static let adjustmentKey = "RafiSignMultitaskCapAdjustment"
    static let overrideKey = "RafiSignMultitaskCapOverride"
    static let cleanStreakKey = "RafiSignMultitaskCleanStreak"
    static let cleanStreakForStepUp = 5
    static let heavyObservedKey = "RafiSignHeavyGuestsObserved"
    static let deathCountKey = "RafiSignMultitaskDeathCount"
    static let ledgerKey = "RafiSignMultitaskOnStage"
    static let generationKey = "RafiSignMultitaskGeneration"
    static let guestPidsKey = "RafiSignMultitaskGuestPids"
    static let restorationKey = "RafiSignRestorationList"
    static let appStampKey = "RafiSignMultitaskAppStamp"
    static let restoredEndsKey = "RafiSignMultitaskRestoredEnds"
    static let pendingRestorationKey = "RafiSignMultitaskPendingRestoration"
    static let restorationDebtKey = "RafiSignMultitaskRestorationDebt"

    enum Tier: String {
        case a, b, c, d
        var baseCap: Int {
            switch self {
            case .a: return 3
            case .b, .c: return 2
            case .d: return 0 // multitask OFF by default on tier D
            }
        }
    }

    static var deviceRAMGiB: Double {
        var size: Int64 = 0
        var len = MemoryLayout<Int64>.size
        sysctlbyname("hw.memsize", &size, &len, nil, 0)
        return Double(size) / 1_073_741_824.0
    }

    static var tier: Tier {
        let ram = deviceRAMGiB
        switch ram {
        case 5.5...: return .a
        case 3.5...: return .b
        case 2.5...: return .c
        default: return .d
        }
    }

    /// The tier cap as first computed for this device (persisted so the
    /// diagnostic and the settings row can show where the cap came from).
    static var tierCap: Int {
        let stored = UserDefaults.standard.integer(forKey: tierCapKey)
        if stored > 0 || UserDefaults.standard.object(forKey: tierCapKey) != nil { return stored }
        let computed = tier.baseCap
        UserDefaults.standard.set(computed, forKey: tierCapKey)
        return computed
    }

    static var adjustment: Int {
        get { UserDefaults.standard.integer(forKey: adjustmentKey) }
        set { UserDefaults.standard.set(newValue, forKey: adjustmentKey) }
    }

    /// W6: how many charged generation ends have been fully repaid
    /// by restoration (every guest relaunched to presenter-done).
    /// Printed beside `deaths` in the summary so the export
    /// distinguishes restored ends from unproven ones instead of
    /// letting the raw event count read as a jetsam count.
    static var restoredEnds: Int {
        get { UserDefaults.standard.integer(forKey: restoredEndsKey) }
        set { UserDefaults.standard.set(newValue, forKey: restoredEndsKey) }
    }

    /// W6: the dataUUIDs whose relaunch would repay the currently
    /// armed restoration debt (the dead set of the generation end
    /// that was charged). Empty unless a debt is armed.
    static var pendingRestoration: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: pendingRestorationKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: pendingRestorationKey) }
    }

    /// W6: whether the latest charged generation end is still
    /// repayable. Armed by beginGeneration's death path; cleared
    /// by full repayment, or forfeited when the next generation
    /// begins (the charge then stands — its stage state has been
    /// superseded).
    static var restorationDebtArmed: Bool {
        get { UserDefaults.standard.bool(forKey: restorationDebtKey) }
        set { UserDefaults.standard.set(newValue, forKey: restorationDebtKey) }
    }

    /// The host app's version/build stamp, compared across
    /// generations to recognise that the app itself changed
    /// (update or install-over) between two generation ends.
    static var currentAppStamp: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short)/\(build)"
    }

    static var userOverride: Int? {
        get {
            UserDefaults.standard.object(forKey: overrideKey) == nil ? nil : UserDefaults.standard.integer(forKey: overrideKey)
        }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: overrideKey) }
            else { UserDefaults.standard.removeObject(forKey: overrideKey) }
        }
    }

    /// Effective cap: override wins; otherwise tier cap + adjustment,
    /// floored at 1 whenever multitask is on at all (tier D's 0 means
    /// "off by default" — an override is how a tier-D user opts in).
    static var effectiveCap: Int {
        if let userOverride { return max(0, userOverride) }
        let base = tierCap
        if base == 0 { return 0 }
        return max(1, base + adjustment)
    }

    static var dockHeaderText: String {
        "لحد \(effectiveCap) على جهازك"
    }

    // MARK: Heavy guests

    /// Observed heavy guests (bundle IDs), learned from the remote caps
    /// table / catalog weights and from §2.8.7's LiveProcess profile
    /// checks. A guest not known heavy is light (catalog `weight`
    /// absent ⇒ light, per the catalog's own rule).
    static var heavyGuests: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: heavyObservedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: heavyObservedKey) }
    }

    static func isHeavy(bundleID: String) -> Bool {
        heavyGuests.contains(bundleID)
    }

    static func slotCost(bundleID: String) -> Int {
        // Tier C: a heavy guest consumes the whole budget (§2.8.8).
        if tier == .c && isHeavy(bundleID: bundleID) { return max(2, effectiveCap) }
        return isHeavy(bundleID: bundleID) ? 2 : 1
    }

    // MARK: On-stage ledger + generation deaths

    struct StageEntry {
        var bundleID: String
        var relativePath: String
        var dataUUID: String
        var launchedAt: Date
    }

    static var onStage: [StageEntry] {
        get {
            let raw = UserDefaults.standard.array(forKey: ledgerKey) as? [[String: Any]] ?? []
            return raw.compactMap { d in
                guard let b = d["bundleID"] as? String, let p = d["relativePath"] as? String,
                      let u = d["dataUUID"] as? String, let t = d["launchedAt"] as? Double else { return nil }
                return StageEntry(bundleID: b, relativePath: p, dataUUID: u, launchedAt: Date(timeIntervalSince1970: t))
            }
        }
        set {
            UserDefaults.standard.set(newValue.map {
                ["bundleID": $0.bundleID, "relativePath": $0.relativePath, "dataUUID": $0.dataUUID,
                 "launchedAt": $0.launchedAt.timeIntervalSince1970] as [String: Any]
            }, forKey: ledgerKey)
        }
    }

    static var slotsInUse: Int {
        onStage.reduce(0) { $0 + slotCost(bundleID: $1.bundleID) }
    }

    static func noteLaunched(bundleID: String, relativePath: String, dataUUID: String) {
        var stage = onStage
        stage.removeAll { $0.dataUUID == dataUUID }
        stage.append(StageEntry(bundleID: bundleID, relativePath: relativePath, dataUUID: dataUUID, launchedAt: Date()))
        onStage = stage
    }

    static func noteExited(dataUUID: String) {
        onStage = onStage.filter { $0.dataUUID != dataUUID }
        var pids = guestPids
        if pids.removeValue(forKey: dataUUID) != nil { guestPids = pids }
    }

    // MARK: Provable liveness (Wave B, round-5 P2)

    /// The last known LiveProcess pid per guest container, learned
    /// from MultitaskAppWindow's initialize callback (the same pid
    /// the launch beacon stamps). Kept apart from the ledger: the
    /// pid arrives after noteLaunched has already written the
    /// entry, and the two must not race each other's writes.
    static var guestPids: [String: Int] {
        get { (UserDefaults.standard.dictionary(forKey: guestPidsKey) as? [String: Int]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: guestPidsKey) }
    }

    static func notePid(_ pid: Int, dataUUID: String) {
        guard pid > 0 else { return }
        var pids = guestPids
        pids[dataUUID] = pid
        guestPids = pids
    }

    /// The only liveness evidence the generation sweep may trust:
    /// (1) a live view controller in THIS process whose guest
    /// answers the getpgid probe (AppSceneViewController.isAppRunning
    /// is exactly that check), or (2) the guest's recorded pid
    /// still answering getpgid in the new generation — a
    /// LiveProcess extension can outlive a host process that was
    /// killed while the guest was on screen, and getpgid is the
    /// tree's proven cross-process probe (the dead-pid guard in
    /// AppSceneViewController.m). A recycled pid could in
    /// principle answer for a dead guest; the consequence is
    /// bounded (the entry stays on stage and is re-probed next
    /// generation, and the switcher/arbitration never read the
    /// ledger) — while the alternative, counting a running guest
    /// as jetsam, is the fabrication this check exists to end.
    static func isProvablyAlive(_ entry: StageEntry) -> Bool {
        if #available(iOS 16.0, *) {
            for vc in AppSceneViewController.liveGuestViewControllers() where vc.dataUUID == entry.dataUUID {
                if vc.isAppRunning { return true }
            }
        }
        if let pid = guestPids[entry.dataUUID], pid > 0 {
            return getpgid(pid_t(pid)) > 0
        }
        return false
    }

    /// Runs once per host launch, before any new launch: closes the
    /// previous generation. Leftover on-stage guests = one presumed
    /// jetsam event (cap -1, floor enforced by effectiveCap). A
    /// previous generation that ended with an empty stage is clean
    /// and builds the clean streak; at five consecutive clean
    /// generations a negative adjustment steps back up by one and
    /// the streak restarts (deep-audit M4: the streak counter was
    /// written-but-never-read dead state). Recovery is bounded
    /// twice — by the streak length and by the adjustment ceiling
    /// of 0 — so it can never exceed the seeded tier cap, and the
    /// step-down path below is untouched.
    ///
    /// Wave B (round-5 P2/P3): the leftover is reconciled BEFORE
    /// any of that. Guests provably alive (isProvablyAlive) keep
    /// their stage slots and count as a clean generation for the
    /// streak; only the unproven remainder takes the death path.
    /// The unproven remainder is also the new restoration list
    /// (P3): the session shape the apps-list header offers to
    /// relaunch after a host restart.
    ///
    /// W6 (Appendix B): two refinements to the death path. A
    /// generation that follows an app change (the version/build
    /// stamp moved since the last generation — an update or an
    /// install-over; a missing stamp on an established ledger IS
    /// an app change, namely the first run of the build that
    /// introduced the stamp) records the death event but takes NO
    /// step-down, leaves the clean streak untouched, and arms no
    /// restoration debt — nothing was charged, so nothing can be
    /// repaid. A normally charged generation arms a restoration
    /// debt instead: if every guest it ended with is relaunched to
    /// presenter-done during this generation, the charge is repaid
    /// (noteRestorationRelaunch). A debt still armed when the next
    /// generation begins is forfeited — the charge stands.
    static func beginGeneration() {
        let previous = UserDefaults.standard.integer(forKey: generationKey)
        UserDefaults.standard.set(previous + 1, forKey: generationKey)
        // A debt armed by the previous beginGeneration had that
        // whole generation to be repaid in; the new generation
        // supersedes the stage state it described.
        if restorationDebtArmed {
            restorationDebtArmed = false
            pendingRestoration = []
        }
        let stamp = currentAppStamp
        let afterAppChange = previous > 0
            && UserDefaults.standard.string(forKey: appStampKey) != stamp
        UserDefaults.standard.set(stamp, forKey: appStampKey)
        let leftover = onStage
        guard previous > 0 else {
            onStage = []
            return
        }
        var alive: [StageEntry] = []
        var dead: [StageEntry] = []
        for entry in leftover {
            if isProvablyAlive(entry) { alive.append(entry) } else { dead.append(entry) }
        }
        if !alive.isEmpty {
            RafiSignHistory.record(kind: "multitask", outcome: "info",
                                   detail: "generation start: \(alive.count) guest(s) provably alive; kept on stage, no death recorded")
        }
        restorationList = dead
        if !dead.isEmpty {
            // RafiSign 2.5.4 (audit-254 D2): name the guests the
            // restoration list now holds, on BOTH death paths
            // (charged and app-change). The 2.5.3 export showed a
            // restoration record in its header but no line saying
            // restoration was ever armed, so "offered" and "never
            // armed" were indistinguishable. Restoration stays
            // MANUAL (the apps-list card) in 2.5.4: auto-consuming
            // the list at launch would have to run LCAppModel
            // .runApp from the launch pass — before the SwiftUI
            // scene and the dock's window-hosting view exist for
            // the guest windows to attach to — and would consume
            // the list in the same launch that writes it,
            // removing the user's «تجاهل» choice; the card's
            // relaunch path also bypasses the auto-relaunch bound
            // (2 per 10 min per app, MultitaskRelaunchManager)
            // that any automatic relaunch must answer to. See
            // fix254-impl.md §D2.
            RafiSignHistory.record(kind: "multitask", outcome: "info",
                                   detail: "restoration armed: \(dead.map(\.bundleID).joined(separator: ",")) await the apps-list card (manual relaunch)")
        }
        guard !dead.isEmpty else {
            let streak = UserDefaults.standard.integer(forKey: cleanStreakKey) + 1
            if streak >= cleanStreakForStepUp && adjustment < 0 {
                adjustment = adjustment + 1
                UserDefaults.standard.set(0, forKey: cleanStreakKey)
                RafiSignHistory.record(kind: "multitask", outcome: "info",
                                       detail: "clean streak \(streak): cap step-up; adjustment now \(adjustment); cap now \(effectiveCap)")
            } else {
                UserDefaults.standard.set(streak, forKey: cleanStreakKey)
            }
            onStage = alive
            return
        }
        // The death EVENT is counted on both paths below — the
        // counter keeps counting events and history stays honest.
        // What the app-change path changes is only the price.
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: deathCountKey) + 1, forKey: deathCountKey)
        if afterAppChange {
            RafiSignHistory.record(kind: "multitask", outcome: "info",
                                   detail: "generation end after app change: \(dead.count) guest(s) on stage at generation end; death recorded, no step-down (app replaced, not jetsam)")
            onStage = alive
            return
        }
        adjustment = adjustment - 1
        UserDefaults.standard.set(0, forKey: cleanStreakKey)
        pendingRestoration = Set(dead.map(\.dataUUID))
        restorationDebtArmed = true
        RafiSignHistory.record(kind: "multitask", outcome: "info",
                               detail: "presumed jetsam: \(dead.count) guest(s) on stage at generation end; cap now \(effectiveCap)")
        onStage = alive
    }

    /// W6 (Appendix B option b): a restoration guest's completed
    /// relaunch repays the step-down its generation end was
    /// charged. Called from the launch beacon's single writer
    /// (RafiSignLaunchBeacon.mark) at the presenter-done stamp, so
    /// EVERY relaunch route counts — the restoration card or a
    /// manual relaunch from the apps list — and only a launch that
    /// actually completed counts: a launch that dies mid-sequence
    /// never stamps presenter-done, so it never repays. Partial
    /// restoration does not repay: the debt clears only when every
    /// guest the charged generation ended with has been relaunched.
    /// On completion the step-down is refunded (bounded by the
    /// adjustment ceiling of 0, like every recovery path here), the
    /// restored-ends counter steps up, and the generation counts as
    /// clean for streak purposes — it builds the streak exactly
    /// like an empty-stage generation end, including the step-up
    /// at five. The record says in words that this generation end
    /// was restored, not jetsam.
    static func noteRestorationRelaunch(dataUUID: String) {
        guard restorationDebtArmed else { return }
        var pending = pendingRestoration
        guard pending.contains(dataUUID) else { return }
        pending.remove(dataUUID)
        pendingRestoration = pending
        guard pending.isEmpty else { return }
        restorationDebtArmed = false
        restoredEnds = restoredEnds + 1
        if adjustment < 0 { adjustment = adjustment + 1 }
        var detail = "restoration complete: charged generation's guest(s) all relaunched (presenter-done); step-down repaid — restored, not jetsam"
        let streak = UserDefaults.standard.integer(forKey: cleanStreakKey) + 1
        if streak >= cleanStreakForStepUp && adjustment < 0 {
            adjustment = adjustment + 1
            UserDefaults.standard.set(0, forKey: cleanStreakKey)
            detail += "; clean streak \(streak): cap step-up"
        } else {
            UserDefaults.standard.set(streak, forKey: cleanStreakKey)
        }
        detail += "; adjustment now \(adjustment); cap now \(effectiveCap)"
        RafiSignHistory.record(kind: "multitask", outcome: "info", detail: detail)
    }

    // MARK: Host-restart restoration list (Wave B, round-5 P3)

    /// Guests that were on stage when the previous host generation
    /// ended and were NOT provably alive at this generation's
    /// start. Their processes are gone — nothing can resurrect a
    /// process — but the session shape survives, so the apps-list
    /// header can offer a one-tap relaunch of exactly those
    /// guests, which is the reachable part of "like a normal app"
    /// after a host death (round-5 §6.4 P3). Written only by
    /// beginGeneration; consumed and cleared by the header card.
    static var restorationList: [StageEntry] {
        get {
            let raw = UserDefaults.standard.array(forKey: restorationKey) as? [[String: Any]] ?? []
            return raw.compactMap { d in
                guard let b = d["bundleID"] as? String, let p = d["relativePath"] as? String,
                      let u = d["dataUUID"] as? String, let t = d["launchedAt"] as? Double else { return nil }
                return StageEntry(bundleID: b, relativePath: p, dataUUID: u, launchedAt: Date(timeIntervalSince1970: t))
            }
        }
        set {
            UserDefaults.standard.set(newValue.map {
                ["bundleID": $0.bundleID, "relativePath": $0.relativePath, "dataUUID": $0.dataUUID,
                 "launchedAt": $0.launchedAt.timeIntervalSince1970] as [String: Any]
            }, forKey: restorationKey)
        }
    }

    static func clearRestorationList() {
        UserDefaults.standard.removeObject(forKey: restorationKey)
    }

    static func restorationSummary() -> String {
        let list = restorationList
        if list.isEmpty { return "none" }
        return list.map { "\($0.bundleID)@\($0.dataUUID)" }.joined(separator: ",")
    }

    // MARK: Launch gate

    enum GateDecision {
        case allow
        case multitaskOffByDefault
        case overCap(oldest: StageEntry)
    }

    static func checkLaunch(bundleID: String) -> GateDecision {
        let cap = effectiveCap
        if cap == 0 { return .multitaskOffByDefault }
        if onStage.contains(where: { $0.bundleID == bundleID }) { return .allow }
        let needed = slotCost(bundleID: bundleID)
        if slotsInUse + needed <= cap { return .allow }
        if let candidate = evictionCandidate() {
            return .overCap(oldest: candidate)
        }
        return .allow
    }

    /// Wave B (round-5 P5): who pays when the cap is spent.
    /// Protection ranks, highest first: the foreground guest (the
    /// live scene that is not detached — rank 2), then a
    /// detached-but-alive guest (rank 1: the user left it on
    /// purpose and is coming back; round-5 §6 is built on it not
    /// being the sacrifice), then any other on-stage guest
    /// (rank 0). The candidate is the LEAST protected entry, ties
    /// broken by age, oldest first. An entry with no live view
    /// controller (a ledger-only guest, or pre-iOS 16) ranks 0 and
    /// ties by age — exactly the pre-Wave-B oldest-first behaviour
    /// for everything the live registry cannot see.
    private static func evictionCandidate() -> StageEntry? {
        guard !onStage.isEmpty else { return nil }
        var rank: [String: Int] = [:]
        if #available(iOS 16.0, *) {
            for vc in AppSceneViewController.liveGuestViewControllers() where vc.isAppRunning {
                rank[vc.dataUUID] = vc.isDetached ? 1 : 2
            }
        }
        return onStage.min { a, b in
            let ra = rank[a.dataUUID] ?? 0
            let rb = rank[b.dataUUID] ?? 0
            if ra != rb { return ra < rb }
            return a.launchedAt < b.launchedAt
        }
    }

    /// The enforcement card's one action: evict the chosen guest
    /// (its window receives the eviction notification and
    /// terminates through the existing show=false path), freeing
    /// its slots.
    static func evict(_ entry: StageEntry) {
        NotificationCenter.default.post(name: Notification.Name("RafiSignEvictMultitaskGuest"),
                                        object: nil, userInfo: ["dataUUID": entry.dataUUID])
        noteExited(dataUUID: entry.dataUUID)
        RafiSignHistory.record(kind: "multitask", outcome: "info",
                               detail: "evicted \(entry.bundleID) at cap \(effectiveCap)")
    }

    static func summary() -> String {
        "tier=\(tier.rawValue) ramGiB=\(String(format: "%.1f", deviceRAMGiB)) tierCap=\(tierCap) adjustment=\(adjustment) override=\(userOverride.map(String.init) ?? "-") effective=\(effectiveCap) deaths=\(UserDefaults.standard.integer(forKey: deathCountKey)) restored=\(restoredEnds) onStage=\(onStage.count)"
    }
}

/// The pending cap decision the apps list presents as the enforcement
/// card (§2.8.8 item 5). runApp's seam fills it; the card's action
/// evicts and relaunches.
final class RafiSignCapGate: ObservableObject {
    static let shared = RafiSignCapGate()

    struct Pending {
        var newGuestName: String
        var newGuestBundleID: String
        var oldest: RafiSignMultitaskCaps.StageEntry
        var cap: Int
        var relaunch: () -> Void
    }

    @Published var pending: Pending?
    @Published var notice: String?
}
