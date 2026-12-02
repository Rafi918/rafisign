//
//  RafiSignProfiles.swift
//  RafiSign batch 1 — features-v1 F4: account profiles.
//
//  A profile captures the host-reachable half of an account's
//  installation: the guest preferences plist and the pairing files
//  (PairingFile_RemoteRP.plist / PairingFile_Lockdown.plist /
//  ALTPairingFile.mobiledevicepairing — PairingFileManager's names in
//  the pinned source), stored under Documents/RafiSign/Profiles/<id>.
//
//  The boundary, stated plainly: the guest's keychain session and
//  certificate are NOT host-reachable, so no profile switch can
//  transplant them. The guided switch therefore follows the spec's own
//  step list — capture current, restore plist + pairing, then the
//  guest's session is verified by the watchdog; a sign-in is asked for
//  ONLY if the restored profile's session is rejected (F4 step 4).
//  Profiles are a Developer-Mode surface except the countdown line
//  (F4 rule); the cap is 4 profiles.
//

import Foundation

struct RafiSignProfile: Identifiable {
    var id: String
    var name: String
    var createdAt: Date

    var directory: URL { RafiSignPaths.profilesDir.appendingPathComponent(id, isDirectory: true) }
    var prefsURL: URL { directory.appendingPathComponent("guestPrefs.plist") }

    static func read(id: String) -> RafiSignProfile? {
        let meta = RafiSignPaths.profilesDir.appendingPathComponent(id).appendingPathComponent("profile.json")
        guard let data = try? Data(contentsOf: meta),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = dict["name"] as? String,
              let created = dict["createdAt"] as? Double else { return nil }
        return RafiSignProfile(id: id, name: name, createdAt: Date(timeIntervalSince1970: created))
    }

    func writeMeta() {
        let dict: [String: Any] = ["name": name, "createdAt": createdAt.timeIntervalSince1970]
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: directory.appendingPathComponent("profile.json"), options: .atomic)
        }
    }
}

enum RafiSignProfiles {
    static let maxProfiles = 4
    static let activeKey = "RafiSignActiveProfile"

    static let pairingFileNames = ["PairingFile_RemoteRP.plist", "PairingFile_Lockdown.plist", "ALTPairingFile.mobiledevicepairing"]

    static var guestDocuments: URL {
        LCPath.docPath.appendingPathComponent("SideStore/Documents", isDirectory: true)
    }

    static func all() -> [RafiSignProfile] {
        RafiSignPaths.ensureDirs()
        guard let children = try? FileManager.default.contentsOfDirectory(at: RafiSignPaths.profilesDir, includingPropertiesForKeys: nil) else { return [] }
        return children.compactMap { RafiSignProfile.read(id: $0.lastPathComponent) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    static var activeID: String? {
        get { UserDefaults.standard.string(forKey: activeKey) }
        set { UserDefaults.standard.set(newValue, forKey: activeKey) }
    }

    /// Captures the CURRENT installation's artefacts into a profile.
    @discardableResult
    static func capture(name: String) -> RafiSignProfile? {
        guard all().count < maxProfiles else { return nil }
        let profile = RafiSignProfile(id: UUID().uuidString, name: name, createdAt: Date())
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: profile.directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: RafiSignPaths.guestPreferencesURL.path) {
                try fm.copyItem(at: RafiSignPaths.guestPreferencesURL, to: profile.prefsURL)
            }
            for file in pairingFileNames {
                let source = guestDocuments.appendingPathComponent(file)
                if fm.fileExists(atPath: source.path) {
                    try fm.copyItem(at: source, to: profile.directory.appendingPathComponent(file))
                }
            }
        } catch {
            return nil
        }
        profile.writeMeta()
        if activeID == nil { activeID = profile.id }
        RafiSignHistory.record(kind: "profile", outcome: "ok", detail: "captured \(name)")
        return profile
    }

    /// Refreshes a stored profile with the current artefacts (the
    /// guided switch's step 1: snapshot the outgoing profile first).
    static func recapture(_ profile: RafiSignProfile) {
        let fm = FileManager.default
        if fm.fileExists(atPath: RafiSignPaths.guestPreferencesURL.path) {
            try? fm.removeItem(at: profile.prefsURL)
            try? fm.copyItem(at: RafiSignPaths.guestPreferencesURL, to: profile.prefsURL)
        }
        for file in pairingFileNames {
            let source = guestDocuments.appendingPathComponent(file)
            let dest = profile.directory.appendingPathComponent(file)
            if fm.fileExists(atPath: source.path) {
                try? fm.removeItem(at: dest)
                try? fm.copyItem(at: source, to: dest)
            }
        }
    }

    enum SwitchStep: String {
        case capturedCurrent
        case restoredArtefacts
        case needsGuestVerification
    }

    /// The guided switch's host-side steps: capture the outgoing
    /// profile, restore the target's plist + pairing, mark it active.
    /// The remaining steps (open the guest, verify, sign in only if
    /// rejected) are user-side and surfaced by the profiles view.
    @discardableResult
    static func beginSwitch(to target: RafiSignProfile) -> [SwitchStep] {
        var steps: [SwitchStep] = []
        if let activeID, let current = RafiSignProfile.read(id: activeID), current.id != target.id {
            recapture(current)
            steps.append(.capturedCurrent)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: target.prefsURL.path) {
            try? fm.removeItem(at: RafiSignPaths.guestPreferencesURL)
            try? fm.copyItem(at: target.prefsURL, to: RafiSignPaths.guestPreferencesURL)
        }
        for file in pairingFileNames {
            let source = target.directory.appendingPathComponent(file)
            let dest = guestDocuments.appendingPathComponent(file)
            if fm.fileExists(atPath: source.path) {
                try? fm.removeItem(at: dest)
                try? fm.copyItem(at: source, to: dest)
            }
        }
        activeID = target.id
        steps.append(.restoredArtefacts)
        steps.append(.needsGuestVerification)
        RafiSignHistory.record(kind: "profile", outcome: "info", detail: "switch -> \(target.name)")
        return steps
    }

    static func delete(_ profile: RafiSignProfile) {
        try? FileManager.default.removeItem(at: profile.directory)
        if activeID == profile.id { activeID = nil }
    }
}
