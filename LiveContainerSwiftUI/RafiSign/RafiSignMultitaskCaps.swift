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
    static func beginGeneration() {
        let previous = UserDefaults.standard.integer(forKey: generationKey)
        UserDefaults.standard.set(previous + 1, forKey: generationKey)
        let leftover = onStage
        guard previous > 0 else {
            onStage = []
            return
        }
        guard !leftover.isEmpty else {
            let streak = UserDefaults.standard.integer(forKey: cleanStreakKey) + 1
            if streak >= cleanStreakForStepUp && adjustment < 0 {
                adjustment = adjustment + 1
                UserDefaults.standard.set(0, forKey: cleanStreakKey)
                RafiSignHistory.record(kind: "multitask", outcome: "info",
                                       detail: "clean streak \(streak): cap step-up; adjustment now \(adjustment); cap now \(effectiveCap)")
            } else {
                UserDefaults.standard.set(streak, forKey: cleanStreakKey)
            }
            onStage = []
            return
        }
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: deathCountKey) + 1, forKey: deathCountKey)
        adjustment = adjustment - 1
        UserDefaults.standard.set(0, forKey: cleanStreakKey)
        RafiSignHistory.record(kind: "multitask", outcome: "info",
                               detail: "presumed jetsam: \(leftover.count) guest(s) on stage at generation end; cap now \(effectiveCap)")
        onStage = []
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
        if let oldest = onStage.min(by: { $0.launchedAt < $1.launchedAt }) {
            return .overCap(oldest: oldest)
        }
        return .allow
    }

    /// The enforcement card's one action: evict the oldest guest (its
    /// window receives the eviction notification and terminates through
    /// the existing show=false path), freeing its slots.
    static func evict(_ entry: StageEntry) {
        NotificationCenter.default.post(name: Notification.Name("RafiSignEvictMultitaskGuest"),
                                        object: nil, userInfo: ["dataUUID": entry.dataUUID])
        noteExited(dataUUID: entry.dataUUID)
        RafiSignHistory.record(kind: "multitask", outcome: "info",
                               detail: "evicted \(entry.bundleID) at cap \(effectiveCap)")
    }

    static func summary() -> String {
        "tier=\(tier.rawValue) ramGiB=\(String(format: "%.1f", deviceRAMGiB)) tierCap=\(tierCap) adjustment=\(adjustment) override=\(userOverride.map(String.init) ?? "-") effective=\(effectiveCap) deaths=\(UserDefaults.standard.integer(forKey: deathCountKey)) onStage=\(onStage.count)"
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
