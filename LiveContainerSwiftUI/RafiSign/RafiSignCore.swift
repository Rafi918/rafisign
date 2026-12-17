//
//  RafiSignCore.swift
//  RafiSign batch 1 — shared foundations for the repair rope (M2/M3),
//  the refresh budget (refresh-hardening H2), the stats footer (H7)
//  and error classification (H3).
//
//  Everything here is deliberately boring: plain UserDefaults stores in
//  the host's standard defaults, JSON files under Documents/RafiSign.
//  No store in this file ever holds a credential, a token, or guest data
//  (repair-rope §6.3 allowlist discipline applies to what we record).
//

import Foundation

enum RafiSignPaths {
    /// Documents/RafiSign — the one directory every RafiSign store lives in.
    static var root: URL {
        LCPath.docPath.appendingPathComponent("RafiSign", isDirectory: true)
    }
    static var snapshotsDir: URL { root.appendingPathComponent("Snapshots", isDirectory: true) }
    static var profilesDir: URL { root.appendingPathComponent("Profiles", isDirectory: true) }
    static var catalogDir: URL { root.appendingPathComponent("Catalog", isDirectory: true) }

    static func ensureDirs() {
        let fm = FileManager.default
        for dir in [root, snapshotsDir, profilesDir, catalogDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// The guest SideStore preferences plist — the same file the phase-8
    /// seed writes (RafiSignFirstRun). Host-side reads/writes only.
    static var guestPreferencesURL: URL {
        LCPath.docPath
            .appendingPathComponent("SideStore/Library/Preferences", isDirectory: true)
            .appendingPathComponent("com.SideStore.SideStore.plist")
    }

    static func readGuestPreferences() -> [String: Any] {
        guard let data = try? Data(contentsOf: guestPreferencesURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [:] }
        return plist
    }

    /// Atomic read-modify-write of the guest preferences plist, mirroring
    /// the phase-8 seed's write path exactly.
    static func mutateGuestPreferences(_ mutate: (inout [String: Any]) -> Void) {
        var prefs = readGuestPreferences()
        mutate(&prefs)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: prefs, format: .xml, options: 0) else { return }
        try? FileManager.default.createDirectory(at: guestPreferencesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: guestPreferencesURL, options: .atomic)
    }
}

/// 2.6.6 strong log: one timestamped, credential-free line per
/// step (seed decision, certificate read + which keychain service
/// answered, quota before/after, every guest verdict), appended
/// to Documents/RafiSign/RafiSignLog.txt. The diagnostic export
/// tails this file and the guest import log; the repair screen
/// shares the combined file. Never log an email, token, password
/// or certificate — reasons, counts, bundle ids and service names
/// only. Capped like the import log (oldest half dropped).
enum RafiSignLog {
    static var fileURL: URL { RafiSignPaths.root.appendingPathComponent("RafiSignLog.txt") }
    static var importLogURL: URL {
        LCPath.docPath.appendingPathComponent("SideStore/Documents/RafiSignImportLog.txt")
    }
    private static let lock = NSLock()

    static func line(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        RafiSignPaths.ensureDirs()
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp) \(message)\n"
        if let existing = try? Data(contentsOf: fileURL), existing.count > 256 * 1024 {
            var kept = existing.suffix(existing.count / 2)
            if let nl = kept.firstIndex(of: 0x0A) { kept = kept.suffix(from: kept.index(after: nl)) }
            try? (Data(kept) + Data(text.utf8)).write(to: fileURL, options: .atomic)
            return
        }
        if let fh = try? FileHandle(forWritingTo: fileURL) {
            fh.seekToEndOfFile(); fh.write(Data(text.utf8)); try? fh.close()
        } else {
            try? Data(text.utf8).write(to: fileURL, options: .atomic)
        }
    }

    static func tail(of url: URL, lines: Int) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n", omittingEmptySubsequences: true).suffix(lines).map(String.init))
    }
}

// MARK: - Error classification (refresh-hardening §2.3, repair-rope H3)

enum RafiSignErrorClass: String {
    case accountLocked = "account-locked"       // -20209 — terminal for automation
    case rateLimited = "rate-limited"           // 429 / 503 / Apple throttling
    case identityMismatch = "identity-mismatch" // -80045/-80046, GSA 401
    case serverDown = "server-down"             // anisette server unreachable / 500
    case pairing = "pairing"                    // pairing record missing/stale
    case certificateState = "certificate-state" // 7460, expired/revoked cert
    case network = "network"                    // generic connectivity
    case unknown = "unknown"

    /// The repair-rope §2 failure class this maps to, for the repair screen.
    var ropeClass: String {
        switch self {
        case .identityMismatch: return "F1"
        case .serverDown: return "F2"
        case .pairing: return "F3"
        case .certificateState: return "F8"
        case .network: return "F9"
        case .accountLocked, .rateLimited: return "F14"
        case .unknown: return "F17"
        }
    }

    /// Whether automation may retry after this class (refresh-hardening
    /// §2.2/§2.3: two same-class failures stop automation for 6 hours;
    /// an account lock stops it outright).
    var automationMayRetry: Bool {
        switch self {
        case .accountLocked: return false
        default: return true
        }
    }

    /// 2.5.8 (audit-258 F4): the plain-Arabic reason + safe next
    /// action a مستخدم sees when an attempt fails with this class.
    /// Before 2.5.8 the classifier's verdict was recorded in history
    /// but the UI showed one bare line for every failure — the user
    /// could not tell a switched-off VPN from an Apple refusal wave.
    /// Every failure surface renders THIS, never a bare «ما انجحت».
    var userReason: String {
        switch self {
        case .accountLocked:
            return "الحساب مقفل عند أبل — التكرار يطوّل القفل، لا تحاول هسه وانتظر"
        case .rateLimited:
            return "خوادم أبل ترفض الطلبات هسه (ازدحام مؤقت) — لا تعيد المحاولة، انتظر وحاول بعد ساعات"
        case .identityMismatch:
            return "بيانات الدخول ما تطابق — سجّل دخول من داخل سايد ستور مرة وحدة"
        case .serverDown:
            return "خادم التهيئة ما يرد — جرّب بعد شوية"
        case .pairing:
            return "ملف الاقتران ناقص أو قديم — كمّل خطوة الاقتران من شاشة الإصلاح"
        case .certificateState:
            return "الشهادة منتهية أو ملغية — يلزم تثبيت من جديد"
        case .network:
            return "الاتصال ضعيف — تأكد من النت وجرّب مرة ثانية"
        case .unknown:
            return "المحاولة ما انجحت — شوف شاشة الإصلاح"
        }
    }
}

enum RafiSignErrorClassifier {
    static func classify(code: Int?, message: String) -> RafiSignErrorClass {
        let text = message.lowercased()
        if code == -20209 || text.contains("20209") || text.contains("account is locked") || text.contains("account locked") {
            return .accountLocked
        }
        if code == -80045 || code == -80046 || text.contains("80045") || text.contains("80046") {
            return .identityMismatch
        }
        if code == 7460 || text.contains("7460") {
            return .certificateState
        }
        if text.contains("pairing") {
            return .pairing
        }
        if code == 429 || code == 503 || text.contains("too many") || text.contains("rate limit") || text.contains("temporarily unavailable") {
            return .rateLimited
        }
        if code == 401 || text.contains("unauthorized") {
            return .identityMismatch
        }
        if code == 500 || text.contains("anisette") && (text.contains("fail") || text.contains("unreachable") || text.contains("could not")) {
            return .serverDown
        }
        if text.contains("certificate") && (text.contains("expir") || text.contains("revok")) {
            return .certificateState
        }
        if text.contains("internet") || text.contains("network") || text.contains("timed out") || text.contains("offline") {
            return .network
        }
        return .unknown
    }

    static func classify(error: Error) -> RafiSignErrorClass {
        let ns = error as NSError
        return classify(code: ns.code, message: error.localizedDescription)
    }
}

// MARK: - History store + refresh budget (repair-rope M3, hardening H2)

/// One append-only record of something the repair system did or saw.
/// Codable-by-dictionary so the store survives any single bad entry.
struct RafiSignHistoryEntry {
    var ts: Date
    var kind: String          // refresh-attempt, refresh-success, guard-repair, signin, update, snapshot, clone, profile, handover
    var outcome: String       // ok, failed, refused, info
    var errorClass: String?   // RafiSignErrorClass raw value when outcome == failed
    var detail: String        // short, credential-free
    /// 2.5.5 (audit-255 C2): how many consecutive identical records
    /// this entry stands for. record() folds a repeat of the newest
    /// entry into it instead of appending, so one repeating source
    /// can no longer evict every other fact from the store (or from
    /// the export's latest-40 window). Pre-2.5.5 entries carry no
    /// "repeat" key and read as 1.
    var repeatCount: Int = 1

    var dict: [String: Any] {
        var d: [String: Any] = ["ts": ts.timeIntervalSince1970, "kind": kind, "outcome": outcome, "detail": detail]
        if let errorClass { d["errorClass"] = errorClass }
        if repeatCount > 1 { d["repeat"] = repeatCount }
        return d
    }

    init(ts: Date = Date(), kind: String, outcome: String, errorClass: String? = nil, detail: String) {
        self.ts = ts; self.kind = kind; self.outcome = outcome; self.errorClass = errorClass; self.detail = detail
    }

    init?(dict: [String: Any]) {
        guard let ts = dict["ts"] as? Double, let kind = dict["kind"] as? String,
              let outcome = dict["outcome"] as? String, let detail = dict["detail"] as? String else { return nil }
        self.ts = Date(timeIntervalSince1970: ts)
        self.kind = kind; self.outcome = outcome; self.detail = detail
        self.errorClass = dict["errorClass"] as? String
        self.repeatCount = dict["repeat"] as? Int ?? 1
    }
}

enum RafiSignHistory {
    static let key = "RafiSignRepairHistory"
    private static let maxEntries = 400
    /// X4: record() is a read-modify-write over shared defaults;
    /// interleaved writers (watchdog, UI, background) could drop each
    /// other's entries. Serialise it.
    private static let recordLock = NSLock()

    static func all() -> [RafiSignHistoryEntry] {
        let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        return raw.compactMap(RafiSignHistoryEntry.init(dict:))
    }

    /// 2.5.5 (audit-255 C2): kinds a counter reads are NEVER
    /// folded. The refresh budget counts individual refresh-attempt
    /// entries (automatedAttemptsToday / classIsStopped below) —
    /// merging two failed attempts into one entry would silently
    /// halve the counted attempts and weaken the account-lock stop
    /// rules. Coalescing is for diagnostic kinds only; this set is
    /// the explicit opt-out.
    private static let coalescingExcludedKinds: Set<String> = ["refresh-attempt"]

    static func record(kind: String, outcome: String, errorClass: RafiSignErrorClass? = nil, detail: String) {
        recordLock.lock()
        defer { recordLock.unlock() }
        var entries = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        // 2.5.5 (audit-255 C2): fold a consecutive identical record
        // into the newest entry (repeat count + fresh timestamp)
        // instead of appending. On the 2.5.4 device test, ~15
        // identical guest-request/deduped pairs plus five identical
        // canary lines evicted every other fact from the export's
        // latest-40 window; a run of duplicates now costs exactly
        // one entry, however long it runs.
        if !coalescingExcludedKinds.contains(kind),
           let last = entries.last,
           (last["kind"] as? String) == kind,
           (last["outcome"] as? String) == outcome,
           (last["errorClass"] as? String) == errorClass?.rawValue,
           (last["detail"] as? String) == detail {
            var folded = last
            folded["ts"] = Date().timeIntervalSince1970
            folded["repeat"] = (last["repeat"] as? Int ?? 1) + 1
            entries[entries.count - 1] = folded
            UserDefaults.standard.set(entries, forKey: key)
            return
        }
        let entry = RafiSignHistoryEntry(kind: kind, outcome: outcome, errorClass: errorClass?.rawValue, detail: detail)
        entries.append(entry.dict)
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        UserDefaults.standard.set(entries, forKey: key)
    }

    // MARK: Refresh budget (refresh-hardening §2.1: ONE counter for every
    // automated attempt — watchdog, background and update windows alike.
    // ≤3 automated attempts/day, ≥6h spacing, 1 per run; manual refreshes
    // from inside SideStore never touch this counter.)

    static let budgetDailyCap = 3
    static let budgetMinSpacing: TimeInterval = 6 * 3600
    static let sameClassStopWindow: TimeInterval = 6 * 3600

    static func automatedAttemptsToday() -> [RafiSignHistoryEntry] {
        let cal = Calendar.current
        return all().filter { $0.kind == "refresh-attempt" && cal.isDateInToday($0.ts) }
    }

    static func lastAutomatedAttempt() -> RafiSignHistoryEntry? {
        all().last { $0.kind == "refresh-attempt" }
    }

    /// Two failures of the same class inside the stop window halt
    /// automation for that class until the window passes (§2.3).
    static func classIsStopped(_ cls: RafiSignErrorClass) -> Bool {
        let cutoff = Date().addingTimeInterval(-sameClassStopWindow)
        let fails = all().filter { $0.kind == "refresh-attempt" && $0.outcome == "failed" && $0.errorClass == cls.rawValue && $0.ts > cutoff }
        return fails.count >= 2
    }

    enum BudgetDecision {
        case allowed
        case dailyCapReached
        case tooSoon(sinceLast: TimeInterval)
        case classStopped(RafiSignErrorClass)
        case accountLockedStop
    }

    static func budgetDecision() -> BudgetDecision {
        // W7: a −20209 account lock is TERMINAL (H2) wherever it was
        // recorded — any kind, not only as the most recent refresh
        // attempt — and it holds until a VERIFIED success postdates
        // it. Checked first, ahead of the daily cap.
        if let lock = all().last(where: { $0.errorClass == RafiSignErrorClass.accountLocked.rawValue }),
           (lastVerifiedRefresh ?? .distantPast) <= lock.ts {
            return .accountLockedStop
        }
        if automatedAttemptsToday().count >= budgetDailyCap {
            return .dailyCapReached
        }
        if let last = lastAutomatedAttempt() {
            let since = Date().timeIntervalSince(last.ts)
            if since < budgetMinSpacing {
                return .tooSoon(sinceLast: since)
            }
        }
        // W7: the same-class stop is evaluated for the class of the
        // last FAILED attempt — an intervening attempt of another
        // class must not lift a stop that is still in force — and a
        // later verified success clears it.
        if let lastFail = all().last(where: { $0.kind == "refresh-attempt" && $0.outcome == "failed" }),
           let raw = lastFail.errorClass, let cls = RafiSignErrorClass(rawValue: raw),
           classIsStopped(cls),
           (lastVerifiedRefresh ?? .distantPast) <= lastFail.ts {
            return .classStopped(cls)
        }
        return .allowed
    }

    static func recordRefreshAttempt(outcome: String, errorClass: RafiSignErrorClass? = nil, detail: String) {
        record(kind: "refresh-attempt", outcome: outcome, errorClass: errorClass, detail: detail)
        // W3: only a VERIFIED success ("ok" — the expiry provably
        // moved) earns the success counter and the verified stamp.
        // "unverified" attempts are recorded for the budget's sake but
        // move neither counter and never calm the ladder.
        if outcome == "ok" {
            RafiSignStats.bump("refreshSuccess")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "RafiSignLastVerifiedRefresh")
        } else if outcome == "failed" {
            RafiSignStats.bump("refreshFail")
        }
    }

    static var lastVerifiedRefresh: Date? {
        let t = UserDefaults.standard.double(forKey: "RafiSignLastVerifiedRefresh")
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }
}

// MARK: - ObjC history bridge (playkill round-2 fix, item 1)

/// AppSceneViewController (ObjC) must land launch-failure and
/// dealloc records in the same repair history the diagnostic export
/// prints. RafiSignHistory is a Swift-only enum, so this thin @objc
/// recorder forwards to it — same store, same lock, same entry
/// format; no second writer is introduced.
@objc final class RafiSignHistoryRecorder: NSObject {
    @objc static func record(kind: String, outcome: String, detail: String) {
        RafiSignHistory.record(kind: kind, outcome: outcome, detail: detail)
    }
}

// MARK: - Launch-stage beacon (playkill round-3 fix, item 1)

/// The round-2 recorders all live in the process that dies and fire
/// on events a host death pre-empts — three investigation rounds
/// ended at `cause=-` for exactly that reason (round-3 report §1/§5).
/// The beacon is the opposite shape: the launch sequence stamps a
/// stage marker into the app-group defaults SYNCHRONOUSLY at each
/// stage, and defaults writes are mediated by cfprefsd, so the stamp
/// survives the host process dying mid-launch. The diagnostic export
/// prints the last stage reached, so the next silent death — from
/// any cause — names its own stage instead of nothing. Minimal by
/// design: stage string + timestamp, plus — since round-5 step 1 —
/// the dataUUID of the container whose launch is stamping, when
/// the stamping site knows it (the beacon is a single last-write
/// record, so without the UUID a stamp left at `pid` by a
/// superseded attempt is indistinguishable from the current
/// attempt's; round-5 report §3). Still no bundle id. A
/// successful launch leaves the beacon at "presenter-done"; the
/// next launch overwrites it starting from "signed".
enum RafiSignLaunchBeacon {
    static let stageKey = "RafiSignLaunchStage"
    static let stageAtKey = "RafiSignLaunchStageAt"
    static let dataUUIDKey = "RafiSignLaunchStageDataUUID"

    static func mark(_ stage: String) {
        mark(stage, dataUUID: nil)
    }

    static func mark(_ stage: String, dataUUID: String?) {
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(stage, forKey: stageKey)
        defaults.set(Date().timeIntervalSince1970, forKey: stageAtKey)
        if let dataUUID, !dataUUID.isEmpty {
            defaults.set(dataUUID, forKey: dataUUIDKey)
        } else {
            // Sites that stamp before a container is in scope (the
            // "signed" / "window-open" stages) clear any UUID a
            // previous attempt left behind, so the beacon never
            // attributes a stage to the wrong container.
            defaults.removeObject(forKey: dataUUIDKey)
        }
        _ = defaults.synchronize()
        // RafiSign 2.5.1 (W6): a completed launch of a guest whose
        // generation end was charged repays that charge (multitask
        // ledger, Appendix B option b). The beacon is the one
        // place every launch's presenter-done flows through —
        // stamped by both the ObjC presenter and the Swift launch
        // routes — so the repayment hook lives here rather than in
        // any single relaunch path.
        if stage == "presenter-done", let dataUUID, !dataUUID.isEmpty {
            RafiSignMultitaskCaps.noteRestorationRelaunch(dataUUID: dataUUID)
        }
    }

    static var last: (stage: String, at: Date?, dataUUID: String?)? {
        let defaults = LCUtils.appGroupUserDefault
        guard let stage = defaults.string(forKey: stageKey) else { return nil }
        let t = defaults.double(forKey: stageAtKey)
        return (stage, t > 0 ? Date(timeIntervalSince1970: t) : nil, defaults.string(forKey: dataUUIDKey))
    }
}

/// ObjC bridge, same pattern as RafiSignHistoryRecorder above: the
/// launch stages inside LCUtils and AppSceneViewController stamp
/// through here so there is exactly one writer implementation.
@objc final class RafiSignLaunchBeaconRecorder: NSObject {
    @objc static func mark(stage: String) {
        RafiSignLaunchBeacon.mark(stage)
    }

    @objc static func mark(stage: String, dataUUID: String?) {
        RafiSignLaunchBeacon.mark(stage, dataUUID: dataUUID)
    }
}

// MARK: - Stats counters (refresh-hardening §5.2 / H7 footer)

enum RafiSignStats {
    private static let key = "RafiSignStatsCounters"

    static func bump(_ name: String) {
        var counters = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        counters[name, default: 0] += 1
        UserDefaults.standard.set(counters, forKey: key)
    }

    static func value(_ name: String) -> Int {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[name] ?? 0
    }

    /// The exact footer format from refresh-hardening §5.2 — appended to
    /// every diagnostic export (H7). Aggregate counts only, never content.
    static func footer() -> String {
        let refreshOK = value("refreshSuccess")
        let refreshFail = value("refreshFail")
        let installs = value("installs")
        let snapshots = value("snapshots")
        let clones = value("clones")
        let days: Int = {
            guard let first = RafiSignHistory.all().first else { return 0 }
            return max(0, Calendar.current.dateComponents([.day], from: first.ts, to: Date()).day ?? 0)
        }()
        return "RAFISIGN-STATS v1 refresh-ok=\(refreshOK) refresh-fail=\(refreshFail) installs=\(installs) snapshots=\(snapshots) clones=\(clones) days=\(days)"
    }
}

// MARK: - User overrides (repair-rope M2)

/// A deliberate user deviation from a guarded value. Overrides are
/// honoured by the guard, surfaced on the repair screen, and expire by
/// the two-consecutive-launches rule (§4.2): an override whose value no
/// longer matches reality on two launches in a row is dropped and the
/// guarded value is restored.
enum RafiSignOverrides {
    static let key = "RafiSignUserOverrides"

    struct Override {
        var value: String
        var setAt: Date
        var mismatchedLaunches: Int
    }

    static func all() -> [String: Override] {
        guard let raw = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] else { return [:] }
        var out: [String: Override] = [:]
        for (k, v) in raw {
            out[k] = Override(value: v["value"] as? String ?? "",
                              setAt: Date(timeIntervalSince1970: v["setAt"] as? Double ?? 0),
                              mismatchedLaunches: v["mismatchedLaunches"] as? Int ?? 0)
        }
        return out
    }

    static func set(_ settingKey: String, value: String) {
        var raw = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
        raw[settingKey] = ["value": value, "setAt": Date().timeIntervalSince1970, "mismatchedLaunches": 0]
        UserDefaults.standard.set(raw, forKey: key)
    }

    static func clear(_ settingKey: String) {
        var raw = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
        raw.removeValue(forKey: settingKey)
        UserDefaults.standard.set(raw, forKey: key)
    }

    /// Records one launch's comparison for an override. Returns true when
    /// the override has now stood down (two consecutive mismatches).
    @discardableResult
    static func noteLaunchComparison(settingKey: String, currentValueMatchesOverride: Bool) -> Bool {
        var raw = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
        guard var entry = raw[settingKey] else { return false }
        if currentValueMatchesOverride {
            entry["mismatchedLaunches"] = 0
            raw[settingKey] = entry
            UserDefaults.standard.set(raw, forKey: key)
            return false
        }
        let count = (entry["mismatchedLaunches"] as? Int ?? 0) + 1
        if count >= 2 {
            raw.removeValue(forKey: settingKey)
            UserDefaults.standard.set(raw, forKey: key)
            return true
        }
        entry["mismatchedLaunches"] = count
        raw[settingKey] = entry
        UserDefaults.standard.set(raw, forKey: key)
        return false
    }
}
