//
//  RafiSignStandaloneSanitizer.swift
//  RafiSign 2.5.2 — entitlement sanitizer for the standalone
//  handoff ONLY (fix252-standalone.md §3).
//  RafiSign 2.5.5 — fail-closed rework (audit-255 B).
//
//  Root cause it fixes: IPAs resigned "install-anywhere" style
//  (TrollStore-shaped) carry a kitchen-sink entitlement set under
//  a fake team — every capability Apple sells (HealthKit,
//  HomeKit, Siri, iCloud, push, Wallet, Network Extension, the
//  kernel memory limits, …). Inside a guest that set is harmless
//  (guests never talk to Apple; LC even reads the guest's own
//  entitlements at runtime). But a standalone install hands the
//  bundle to the embedded SideStore, which faithfully asks Apple
//  to enable every implied capability on the new App ID — and a
//  FREE team is refused with the verbatim portal error "The
//  selected team does not have a program membership that is
//  eligible for this feature. (-1)", aborting the whole install.
//
//  The fix lives at the one seam we own: before a bundle is
//  handed to SideStore, every binary's entitlement set is
//  rewritten to the free-team-safe whitelist below. SideStore
//  registers/remaps the kept keys itself and the provisioning
//  profile replaces the values at its own signing step — the
//  keys only ever did damage by being ASKED for.
//
//  2.5.5 (audit-255 B): the 2.5.2 sanitizer could certify a dirty
//  bundle clean without touching it — on the 2.5.4 device test
//  the handoff record carried no sanitize= suffix at all, i.e.
//  needsSanitizing said "clean" over YouTube's 41-key set. Three
//  holes, all closed here:
//   1. The entitlement getter reads superblob slot 5 (XML) only;
//      a binary carrying DER-only entitlements (slot 7) read as
//      entitlement-free. readEntitlements now reads slot 7's key
//      set as well (getExecutableDEREntitlementKeys), and ANY
//      slot that exists but cannot be read marks the binary
//      UNREADABLE — and unreadable means "needs sanitizing",
//      never "clean".
//   2. Sanitizing CONSTRUCTS the replacement dict from the
//      whitelist instead of deleting keys from a parsed original,
//      so an unparseable set cannot pass through; a binary with
//      no readable original is signed with an empty constructed
//      dict (nothing is asked for; the installer's own signing
//      stamps the real profile values).
//   3. Whitelisted keys no longer keep foreign VALUES:
//      application-groups and keychain-access-groups are dropped
//      from the keep-list entirely (audit fix 2 — SideStore
//      registers its own groups for the new App ID; a kept value
//      carrying another team's prefix can only hurt).
//  And the handoff now verifies what it ships: verifyLeaks
//  re-reads the staged bundle after sanitizing, and the callers
//  refuse the handoff if any non-whitelisted key survives
//  (audit fix 4).
//
//  The guest path never reaches this file: it is called from the
//  two standalone handoffs only (the converter's package() and
//  the install sheet's applyReal()).
//

import Foundation

enum RafiSignStandaloneSanitizer {
    enum SanitizerError: LocalizedError {
        case signerUnavailable
        case unparsableEntitlements(path: String)
        case signFailed(path: String)

        var errorDescription: String? {
            switch self {
            case .signerUnavailable:
                return "ZSigner unavailable"
            case .unparsableEntitlements(let path):
                return "unparsable entitlements: \(path)"
            case .signFailed(let path):
                return "adhoc re-sign failed: \(path)"
            }
        }
    }

    /// The free-team-safe whitelist (fix design §3.2): every key
    /// a free team can actually hold. SideStore registers/remaps
    /// these itself; the values are replaced by the provisioning
    /// profile regardless. EVERY other key is dropped.
    /// 2.5.5 (audit-255 B fix 2): application-groups and
    /// keychain-access-groups are NO LONGER kept — the 2.5.2
    /// filter kept their values verbatim, and on Rafi's YouTube
    /// those values are five app groups and keychain groups
    /// carrying a FOREIGN team's prefix (group.W36ZX8Y74U.*,
    /// W36ZX8Y74U.*): a request asking a free team to register
    /// another team's groups is ineligible on its face. Dropping
    /// is the smaller, provable change (SideStore registers its
    /// own groups for the new App ID).
    private static let whitelist: Set<String> = [
        "application-identifier",
        "com.apple.developer.team-identifier",
        "get-task-allow",
        "com.apple.developer.default-data-protection",
    ]

    // MARK: - Target binaries

    private struct TargetBinary {
        var path: String
        var bundleID: String
    }

    /// The app executable, every PlugIns/*.appex executable, and
    /// any Watch/*.app executable — each identified by its own
    /// bundle's Info.plist (CFBundleExecutable / CFBundleIdentifier).
    private static func targetBinaries(in appURL: URL) -> [TargetBinary] {
        var targets: [TargetBinary] = []
        func addBundle(_ bundleURL: URL) {
            guard let info = NSDictionary(contentsOfFile: bundleURL.appendingPathComponent("Info.plist").path),
                  let execName = info["CFBundleExecutable"] as? String else { return }
            targets.append(TargetBinary(
                path: bundleURL.appendingPathComponent(execName).path,
                bundleID: info["CFBundleIdentifier"] as? String ?? ""))
        }
        addBundle(appURL)
        let fm = FileManager.default
        let plugIns = appURL.appendingPathComponent("PlugIns")
        if let entries = try? fm.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "appex" {
                addBundle(entry)
            }
        }
        let watchDir = appURL.appendingPathComponent("Watch")
        if let entries = try? fm.contentsOfDirectory(at: watchDir, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "app" {
                addBundle(entry)
            }
        }
        return targets
    }

    // MARK: - Entitlement reading (2.5.5: fail-closed)

    /// What one binary's signature actually carries, read from
    /// BOTH entitlement slots. `xmlDict` is the parsed slot-5
    /// (XML) set, nil when the binary has no XML slot. `derKeys`
    /// is slot 7's (DER) top-level key set, nil when the binary
    /// has no DER slot. `unreadable` is true when a slot EXISTS
    /// but its contents cannot be certified — an XML slot that
    /// will not parse, or a DER slot whose key walk failed (the
    /// getter's sentinel element). Unreadable is a POSITIVE
    /// finding (something is there), never a clean bill.
    private struct EntitlementRead {
        var xmlDict: [String: Any]?
        var derKeys: [String]?
        var unreadable: Bool
    }

    private static func readEntitlements(of target: TargetBinary) -> EntitlementRead {
        var read = EntitlementRead(xmlDict: nil, derKeys: nil, unreadable: false)
        if let xml = getExecutableEntitlementXML(target.path),
           xml != "[LC] entitlement blob index not found.",
           xml != "Failed to find main executable?" {
            // A slot-5 blob (or a getter error string) is there.
            // If it will not parse as a plist dict, the set is
            // present but unreadable — the 2.5.2 code mapped this
            // whole family to "no entitlements, skip untouched"
            // whenever the sentinel matched, and threw into a
            // fallback that shipped the bundle anyway.
            var format = PropertyListSerialization.PropertyListFormat.xml
            if let dict = try? PropertyListSerialization.propertyList(
                from: Data(xml.utf8), format: &format) as? [String: Any] {
                read.xmlDict = dict
            } else {
                read.unreadable = true
            }
        }
        if let keys = getExecutableDEREntitlementKeys(target.path) {
            if keys.contains("[LC] DER entitlement blob unreadable.") {
                // The getter's unreadable sentinel (a DER slot
                // exists but its keys could not be walked). A
                // readable EMPTY dict returns a genuinely empty
                // array instead — that is a certified empty set,
                // not a failure.
                read.unreadable = true
                read.derKeys = []
            } else {
                read.derKeys = keys
            }
        }
        return read
    }

    private static func droppedKeys(xmlDict: [String: Any]?, derKeys: [String]?) -> [String] {
        var dropped = Set<String>()
        if let xmlDict {
            dropped.formUnion(xmlDict.keys.filter { !whitelist.contains($0) })
        }
        if let derKeys {
            dropped.formUnion(derKeys.filter { !whitelist.contains($0) })
        }
        return dropped.sorted()
    }

    /// True iff this binary must be re-signed before handoff:
    /// an unreadable set, or any non-whitelisted key in either
    /// slot. A binary with NO entitlement slots at all is the
    /// only "clean by absence" case.
    private static func targetNeedsSanitizing(_ read: EntitlementRead) -> Bool {
        if read.unreadable { return true }
        return !droppedKeys(xmlDict: read.xmlDict, derKeys: read.derKeys).isEmpty
    }

    /// True iff any target binary of the app needs sanitizing.
    /// Lets genuinely clean apps keep today's byte-identical
    /// handoff — "genuinely" now certifies both slots were read.
    static func needsSanitizing(appURL: URL) -> Bool {
        for target in targetBinaries(in: appURL) {
            if targetNeedsSanitizing(readEntitlements(of: target)) { return true }
        }
        return false
    }

    // MARK: - Sanitizing (2.5.5: construct, don't delete)

    /// The outcome of one sanitize pass, for the handoff history
    /// line (verify-what-you-ship, audit-255 B fix 4): what was
    /// stripped, per bundle, and how the replacement was built.
    struct SanitizeReport {
        struct BundleResult {
            var bundleID: String
            var droppedKeys: [String]
            /// No XML slot: the DER slot carried the set, so the
            /// replacement was constructed without a readable
            /// original to preserve identity values from.
            var derOnly: Bool
            /// A slot existed but could not be read; the
            /// replacement was constructed blind (fail-closed).
            var unreadable: Bool
            /// Values dropped with the group/keychain keys, from
            /// the readable original — the foreign-team evidence.
            var droppedGroupValues: [String]
        }
        var bundles: [BundleResult] = []

        var totalDropped: Int { bundles.reduce(0) { $0 + $1.droppedKeys.count } }

        /// The `, sanitize=...` fragment appended to the handoff
        /// history record.
        var historySuffix: String {
            guard !bundles.isEmpty else { return ", sanitize=ok(nothing to strip)" }
            var parts: [String] = []
            var union = Set<String>()
            var groupValues = Set<String>()
            for bundle in bundles {
                union.formUnion(bundle.droppedKeys)
                groupValues.formUnion(bundle.droppedGroupValues)
                var label = bundle.bundleID.isEmpty ? "?" : bundle.bundleID
                if bundle.unreadable { label += "/unreadable-constructed" }
                else if bundle.derOnly { label += "/der-only-constructed" }
                parts.append("\(label): dropped \(bundle.droppedKeys.count)")
            }
            var suffix = ", sanitize=ok(stripped \(totalDropped) keys across \(bundles.count) bundle(s) [\(parts.joined(separator: "; "))]; union: \(union.sorted().joined(separator: ",")))"
            if !groupValues.isEmpty {
                suffix += "; foreign group/keychain values dropped: \(groupValues.sorted().joined(separator: ","))"
            }
            return suffix
        }
    }

    /// Rewrites every dirty target binary's entitlements to a
    /// dict CONSTRUCTED from the whitelist (2.5.5) and re-signs
    /// it through the ZSigner seam — whose sign flow rebuilds
    /// both superblob slots from the given data (ZSign
    /// archo.cpp), so a DER-only original cannot survive the
    /// re-sign either. Construction, per binary: whitelisted keys
    /// take their values from the readable XML original; a binary
    /// with no readable original gets an EMPTY dict — nothing is
    /// asked for, and the installer's own signing stamps the
    /// real profile values. Binaries already clean are left
    /// byte-identical. A failed re-sign throws; the callers'
    /// verify step then refuses the handoff rather than
    /// shipping an uncertified bundle.
    static func sanitizeAppBundle(at appURL: URL) throws -> SanitizeReport {
        var report = SanitizeReport()
        for target in targetBinaries(in: appURL) {
            let read = readEntitlements(of: target)
            guard targetNeedsSanitizing(read) else { continue }
            var constructed: [String: Any] = [:]
            if let dict = read.xmlDict {
                for key in whitelist {
                    if let value = dict[key] { constructed[key] = value }
                }
            }
            let data = try PropertyListSerialization.data(
                fromPropertyList: constructed, format: .xml, options: 0)
            guard try adhocSign(path: target.path, bundleID: target.bundleID, entitlementData: data) else {
                throw SanitizerError.signFailed(path: target.path)
            }
            var groupValues: [String] = []
            if let dict = read.xmlDict {
                for key in ["com.apple.security.application-groups", "keychain-access-groups"] {
                    if let values = dict[key] as? [String] { groupValues.append(contentsOf: values) }
                }
            }
            report.bundles.append(SanitizeReport.BundleResult(
                bundleID: target.bundleID,
                droppedKeys: droppedKeys(xmlDict: read.xmlDict, derKeys: read.derKeys),
                derOnly: read.xmlDict == nil && read.derKeys != nil,
                unreadable: read.unreadable,
                droppedGroupValues: groupValues))
        }
        return report
    }

    // MARK: - Verify what you ship (2.5.5, audit-255 B fix 4)

    /// Re-reads every target binary of the staged bundle (after
    /// sanitizing, or after a fallback) and returns what would
    /// leak to the installer: one "bundleID: key" string per
    /// surviving non-whitelisted key, or "bundleID: unreadable"
    /// per binary whose set still cannot be certified. An empty
    /// result is the only certified-clean verdict; callers refuse
    /// the handoff on any leak instead of discovering it at
    /// Apple's portal as error -1.
    static func verifyLeaks(appURL: URL) -> [String] {
        var leaks: [String] = []
        for target in targetBinaries(in: appURL) {
            let read = readEntitlements(of: target)
            let label = target.bundleID.isEmpty
                ? (target.path as NSString).lastPathComponent : target.bundleID
            if read.unreadable {
                leaks.append("\(label): unreadable")
                continue
            }
            for key in droppedKeys(xmlDict: read.xmlDict, derKeys: read.derKeys) {
                leaks.append("\(label): \(key)")
            }
        }
        return leaks
    }

    // MARK: - ZSigner seam

    /// `+[ZSigner adhocSignMachOAtPath:bundleId:entitlementData:]`
    /// — the exact seam LC itself uses for this operation
    /// (LCUtils.m:458), reached by the same NSClassFromString
    /// dynamic lookup the standalone converter already uses for
    /// PKZipArchiver (zsigner.h is not in the Swift bridging
    /// header). The selector takes three object arguments — one
    /// more than NSObject.perform supports — so the class
    /// method's IMP is invoked directly.
    private typealias AdhocSignFunction =
        @convention(c) (AnyObject, Selector, NSString, NSString, NSData) -> Bool

    private static func adhocSign(path: String, bundleID: String, entitlementData: Data) throws -> Bool {
        let selector = NSSelectorFromString("adhocSignMachOAtPath:bundleId:entitlementData:")
        guard let signerClass = NSClassFromString("ZSigner"),
              let method = class_getClassMethod(signerClass, selector) else {
            throw SanitizerError.signerUnavailable
        }
        let sign = unsafeBitCast(method_getImplementation(method), to: AdhocSignFunction.self)
        return sign(signerClass, selector, path as NSString, bundleID as NSString, entitlementData as NSData)
    }
}
