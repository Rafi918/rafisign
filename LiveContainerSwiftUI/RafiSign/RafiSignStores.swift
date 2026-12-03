//
//  RafiSignStores.swift
//  RafiSign batch 1 — the small persistent stores behind F0 (standalone
//  pins), F2 (guest source records), F6 (Friends Mode) and F7 (visual
//  hiding). All keys live in the host's standard defaults; all of them
//  are RafiSign-owned and never collide with upstream keys.
//

import Foundation

// MARK: - F0: standalone-app routing pins (features-v1 F0)

enum RafiSignStandalonePins {
    static let key = "RafiSignStandalonePins"

    /// Slot 1 is hard-pinned to RafiSign itself and can never be edited
    /// or removed (F0 rule 2): RafiSign's own standalone copy is the
    /// renewal fallback of last resort.
    static let selfBundleID = "me.dev-rafi.rafisign"

    static func pins() -> [String] {
        var stored = UserDefaults.standard.stringArray(forKey: key) ?? []
        if stored.first != selfBundleID {
            stored.removeAll { $0 == selfBundleID }
            stored.insert(selfBundleID, at: 0)
        }
        return Array(stored.prefix(3))
    }

    static func setPin(slot: Int, bundleID: String) {
        guard slot >= 1, slot < 3 else { return } // slot 0 is the hard pin
        var current = pins()
        while current.count <= slot { current.append("") }
        current[slot] = bundleID
        UserDefaults.standard.set(Array(current.prefix(3)), forKey: key)
    }

    /// Routing pins whose app is present as a guest (historical name
    /// kept). M2: this is NOT account slot usage — standalone installs
    /// live outside the container and are not enumerable from inside.
    static func externalSlotsUsed(installedBundleIDs: Set<String>) -> Int {
        pins().filter { !$0.isEmpty && installedBundleIDs.contains($0) }.count
    }
}

// MARK: - F2: guest source records (features-v1 F2, spec-audit B-1)

/// Where a guest came from. Only `catalog` and `manualSource` guests are
/// ever auto-updated (and catalog-only in batch 1's engine); `manualFile`
/// guests are user-managed forever — the record exists so the UI can say
/// so honestly instead of implying coverage.
enum RafiSignGuestSourceKind: String {
    case catalog
    case manualSource
    case manualFile
}

struct RafiSignGuestSourceRecord {
    var kind: RafiSignGuestSourceKind
    var sourceURL: String?        // AltStore-format source the guest came from
    var catalogEntryID: String?   // F9 entry id when kind == .catalog
    var installedVersion: String
    var signedByProfile: String?  // F4: profile active at install/sign time
    /// Wave C: which home the install went to ("guest" / "real"), so
    /// the repair export can tell a container guest from a standalone
    /// install apart. Nil on records written before Wave C (= guest).
    var installType: String?
    /// Wave C / B3-2: the pre-install scan verdict token
    /// ("clean" / "additions" / "dangerous") stored per app for the
    /// repair export. Nil when no scan ran (pre-Wave-C records).
    var scanVerdict: String?

    var dict: [String: Any] {
        var d: [String: Any] = ["kind": kind.rawValue, "installedVersion": installedVersion]
        if let sourceURL { d["sourceURL"] = sourceURL }
        if let catalogEntryID { d["catalogEntryID"] = catalogEntryID }
        if let signedByProfile { d["signedByProfile"] = signedByProfile }
        if let installType { d["installType"] = installType }
        if let scanVerdict { d["scanVerdict"] = scanVerdict }
        return d
    }

    init(kind: RafiSignGuestSourceKind, sourceURL: String? = nil, catalogEntryID: String? = nil, installedVersion: String, signedByProfile: String? = nil, installType: String? = nil, scanVerdict: String? = nil) {
        self.kind = kind; self.sourceURL = sourceURL; self.catalogEntryID = catalogEntryID
        self.installedVersion = installedVersion; self.signedByProfile = signedByProfile
        self.installType = installType; self.scanVerdict = scanVerdict
    }

    init?(dict: [String: Any]) {
        guard let kindRaw = dict["kind"] as? String, let kind = RafiSignGuestSourceKind(rawValue: kindRaw),
              let version = dict["installedVersion"] as? String else { return nil }
        self.kind = kind
        self.sourceURL = dict["sourceURL"] as? String
        self.catalogEntryID = dict["catalogEntryID"] as? String
        self.installedVersion = version
        self.signedByProfile = dict["signedByProfile"] as? String
        self.installType = dict["installType"] as? String
        self.scanVerdict = dict["scanVerdict"] as? String
    }
}

enum RafiSignGuestSources {
    static let key = "RafiSignGuestSources" // [bundleID: record]

    static func record(for bundleID: String) -> RafiSignGuestSourceRecord? {
        guard let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]],
              let raw = all[bundleID] else { return nil }
        return RafiSignGuestSourceRecord(dict: raw)
    }

    static func setRecord(_ record: RafiSignGuestSourceRecord, for bundleID: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
        all[bundleID] = record.dict
        UserDefaults.standard.set(all, forKey: key)
    }

    static func removeRecord(for bundleID: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
        all.removeValue(forKey: bundleID)
        UserDefaults.standard.set(all, forKey: key)
    }

    static func allRecords() -> [String: RafiSignGuestSourceRecord] {
        guard let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] else { return [:] }
        return all.compactMapValues(RafiSignGuestSourceRecord.init(dict:))
    }
}

// MARK: - F7: visual hiding (features-v1 F7)

/// Visual hiding ONLY: bundle paths listed here are filtered out of the
/// apps list rendering. This store must never touch upstream's
/// `isHidden` / `isLocked` / `hiddenApps` / `authenticateUser` — those
/// are the struck Face ID lock machinery, a different feature entirely.
enum RafiSignVisualHiding {
    static let key = "RafiSignVisuallyHiddenGuests" // [relativeBundlePath]

    static func hiddenPaths() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func isHidden(relativeBundlePath: String) -> Bool {
        hiddenPaths().contains(relativeBundlePath)
    }

    static func setHidden(_ hidden: Bool, relativeBundlePath: String) {
        var paths = hiddenPaths()
        if hidden { paths.insert(relativeBundlePath) } else { paths.remove(relativeBundlePath) }
        UserDefaults.standard.set(Array(paths), forKey: key)
    }
}

// MARK: - F6: Friends Mode + Safe Launch (features-v1 F6/F6b)

enum RafiSignMode {
    static let friendsKey = "RafiSignFriendsMode"

    /// True when this install carries the project's developer marker:
    /// the host bundle's Info.plist contains `RafiSignDeveloperInstall`.
    /// Only Rafi's own builds carry it, so students always land in
    /// Friends Mode and the toggle is not even offered without it.
    static var hasDeveloperMarker: Bool {
        Bundle.main.object(forInfoDictionaryKey: "RafiSignDeveloperInstall") != nil
    }

    /// Friends Mode is the default surface. Developer Mode is entered
    /// through upstream's own gesture (5 taps on the version line in
    /// Settings, LCSettingsView) and only on installs carrying the
    /// developer marker — on student builds the gesture is gated off
    /// at that seam, so this is true for the whole session, always.
    /// The persisted `RafiSignFriendsMode` key is the first-run seed's
    /// record of the default, not a user toggle.
    static var friendsModeEnabled: Bool {
        if !hasDeveloperMarker { return true }
        return !DataManager.shared.model.developerMode
    }

    /// F6b Safe Launch: a transient one-shot flag. The host writes the
    /// guest's relativeBundlePath here (standard defaults) AND into the
    /// app-group defaults for the LiveProcess path; LCBootstrap consumes
    /// (reads + removes) it at guest load and overrides the two
    /// tweak-loader values in memory only. The persisted guest settings
    /// and LCPatchRevision are never touched.
    static let safeLaunchKey = "RafiSignSafeLaunch"

    static func armSafeLaunch(relativeBundlePath: String) {
        UserDefaults.standard.set(relativeBundlePath, forKey: safeLaunchKey)
        LCUtils.appGroupUserDefault.set(relativeBundlePath, forKey: safeLaunchKey)
    }

    // X3: disarmSafeLaunch() was removed — dead code with no callers.
}

// MARK: - Pending install context (F3/F2 seam)

/// Wave C: where an install request actually came from. The F2
/// `kind` says how the guest is *managed* afterwards (updates); the
/// origin says how the file *arrived*, which is what Stage 1's
/// source line reports. Pre-Wave-C call sites leave `.legacy` and
/// the report falls back to the kind-based labels they shipped with.
enum RafiSignInstallOrigin: String {
    case legacy
    case catalog
    case manualSource
    case manualFile
    case sharedFile
    case sharedLink
    case update
}

/// Wave C: the hybrid install model's two homes for an app.
enum RafiSignInstallType: String {
    case guest
    case real
}

/// Set by the catalog view and the `rafisign://install` handler right
/// before an install is routed into upstream's install path, consumed
/// once by the install seam in LCAppListView. Anything not set here is
/// treated as a manual file install (the honest default).
///
/// W3 hardening: this used to be ONE global slot — anything that
/// routed an install between a catalog tap and its deep link's
/// arrival (a share handoff, an update offer, a typed URL) consumed
/// or overwrote the catalog context, and the sheet opened having
/// forgotten where the file came from (origin, entry identity and
/// the account-ban flag all lost). Contexts are now keyed by a
/// per-request token; deep-link producers (catalog tap, update
/// offer) embed their token INSIDE the deep link, and the seam
/// consumes only the context whose token the link carries.
enum RafiSignPendingInstall {
    struct Context {
        var kind: RafiSignGuestSourceKind
        var sourceURL: String?
        var catalogEntryID: String?
        var accountBanFlag: Bool
        /// Wave C: arrival origin (Stage 1's source line) and the
        /// type the user chose in the canonical sheet. The sheet
        /// writes `installType` back before the F2 record is stored,
        /// so the record can carry it.
        var origin: RafiSignInstallOrigin = .legacy
        var installType: RafiSignInstallType = .guest
        /// W3: this request's identity. Minted fresh per context;
        /// deep-link producers put it in the link's `ctx` query item.
        var token: String = UUID().uuidString
        /// W3: true when the context travels by deep link (catalog
        /// tap, update offer). A token-less consume never takes a
        /// deep-link-bound context — it belongs to a link still in
        /// flight.
        var deepLinkBound: Bool = false
    }

    private static var pending: [String: Context] = [:]
    private static var pendingSince: [String: Date] = [:]

    /// A deep link that never arrives must not bind a consume
    /// forever; a quarter hour is far beyond any real routing delay.
    private static let maxAge: TimeInterval = 15 * 60

    private static func prune() {
        let cutoff = Date().addingTimeInterval(-maxAge)
        for (token, since) in pendingSince where since < cutoff {
            pending[token] = nil
            pendingSince[token] = nil
        }
    }

    static func set(_ context: Context) {
        prune()
        pending[context.token] = context
        pendingSince[context.token] = Date()
    }

    /// The token-carrying consume: returns (and removes) ONLY the
    /// context minted for this exact request. A mismatched or
    /// already-consumed token yields nil and leaves every other
    /// pending context untouched.
    static func consume(matching token: String) -> Context? {
        prune()
        defer {
            pending[token] = nil
            pendingSince[token] = nil
        }
        return pending[token]
    }

    /// The legacy token-less consume (share handoffs, plist
    /// resolution, file links — arrivals that carry no token): it
    /// may take a pending context ONLY when exactly one
    /// non-deep-link-bound context is outstanding. A deep-link-bound
    /// context is never taken here, and an ambiguous pile-up takes
    /// nothing rather than guessing.
    static func consume() -> Context? {
        prune()
        let candidates = pending.values.filter { !$0.deepLinkBound }
        guard candidates.count == 1, let only = candidates.first else { return nil }
        pending[only.token] = nil
        pendingSince[only.token] = nil
        return only
    }
}
