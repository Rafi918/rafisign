//
//  RafiSignStandaloneSanitizer.swift
//  RafiSign 2.5.2 — entitlement sanitizer for the standalone
//  handoff ONLY (fix252-standalone.md §3).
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
//  registers/remaps the kept keys itself (app groups, keychain
//  groups) and the provisioning profile replaces the values at
//  its own signing step — the keys only ever did damage by being
//  ASKED for.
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
    private static let whitelist: Set<String> = [
        "application-identifier",
        "com.apple.developer.team-identifier",
        "com.apple.security.application-groups",
        "keychain-access-groups",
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

    // MARK: - Entitlement reading / filtering

    /// One binary's parsed entitlement dict, read with the
    /// existing `getExecutableEntitlementXML` (LCMachOUtils).
    /// nil when the binary carries no entitlements slot at all —
    /// such binaries are skipped untouched by both entry points.
    /// Throws when a slot exists but will not parse: an unreadable
    /// set can never be certified clean.
    private static func entitlements(of target: TargetBinary) throws -> [String: Any]? {
        guard let xml = getExecutableEntitlementXML(target.path),
              xml != "[LC] entitlement blob index not found.",
              xml != "Failed to find main executable?" else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let dict = try? PropertyListSerialization.propertyList(
            from: Data(xml.utf8), format: &format) as? [String: Any] else {
            throw SanitizerError.unparsableEntitlements(path: target.path)
        }
        return dict
    }

    private static func droppedKeys(in dict: [String: Any]) -> [String] {
        dict.keys.filter { !whitelist.contains($0) }
    }

    /// True iff any target binary carries a non-whitelisted key
    /// (or an entitlement set that will not parse). Lets clean
    /// apps keep today's byte-identical handoff.
    static func needsSanitizing(appURL: URL) -> Bool {
        for target in targetBinaries(in: appURL) {
            let dict: [String: Any]?
            do {
                dict = try entitlements(of: target)
            } catch {
                return true
            }
            guard let dict else { continue }
            if !droppedKeys(in: dict).isEmpty { return true }
        }
        return false
    }

    /// Rewrites every target binary's entitlements to the
    /// whitelist and re-signs it through the ZSigner seam.
    /// Returns the total number of keys dropped across all
    /// binaries. Binaries whose set is already clean are left
    /// byte-identical; a failed re-sign throws, and the caller
    /// falls back to the unsanitized handoff (fix design §3.4).
    @discardableResult
    static func sanitizeAppBundle(at appURL: URL) throws -> Int {
        var totalDropped = 0
        for target in targetBinaries(in: appURL) {
            guard let dict = try entitlements(of: target) else { continue }
            let dropped = droppedKeys(in: dict)
            if dropped.isEmpty { continue }
            var filtered = dict
            for key in dropped { filtered.removeValue(forKey: key) }
            let data = try PropertyListSerialization.data(
                fromPropertyList: filtered, format: .xml, options: 0)
            guard try adhocSign(path: target.path, bundleID: target.bundleID, entitlementData: data) else {
                throw SanitizerError.signFailed(path: target.path)
            }
            totalDropped += dropped.count
        }
        return totalDropped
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
