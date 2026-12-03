//
//  RafiSignSnapshots.swift
//  RafiSign batch 1 — features-v1 F5 (guest data snapshots) and
//  features-v2 V2-2 (guest clones).
//
//  A snapshot is a plain folder copy of a guest's data containers —
//  no archive format, no encryption, nothing a future build cannot
//  read. Restore always snapshots the current state first, so a bad
//  restore is itself recoverable. A clone is the same app installed
//  again under a new folder with a fresh data identity: upstream's
//  own first-launch path provisions its container.
//

import Foundation

struct RafiSignSnapshot: Identifiable {
    var id: String { directory.lastPathComponent }
    var bundleID: String
    var directory: URL
    var createdAt: Date
    var sizeBytes: Int64
    var pinned: Bool
    var containerFolders: [String]

    var manifestURL: URL { directory.appendingPathComponent("snapshot.json") }

    static func read(from directory: URL) -> RafiSignSnapshot? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("snapshot.json")),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bundleID = dict["bundleID"] as? String,
              let created = dict["createdAt"] as? Double else { return nil }
        return RafiSignSnapshot(
            bundleID: bundleID,
            directory: directory,
            createdAt: Date(timeIntervalSince1970: created),
            sizeBytes: (dict["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
            pinned: dict["pinned"] as? Bool ?? false,
            containerFolders: dict["containers"] as? [String] ?? []
        )
    }

    func writeManifest() {
        let dict: [String: Any] = [
            "bundleID": bundleID,
            "createdAt": createdAt.timeIntervalSince1970,
            "sizeBytes": sizeBytes,
            "pinned": pinned,
            "containers": containerFolders,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }
}

enum RafiSignSnapshots {
    static let keepUnpinned = 2
    static let maxPinned = 2

    static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private static func freeSpace() -> Int64 {
        let values = try? LCPath.docPath.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func snapshots(for bundleID: String) -> [RafiSignSnapshot] {
        let dir = RafiSignPaths.snapshotsDir.appendingPathComponent(bundleID, isDirectory: true)
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return children.compactMap(RafiSignSnapshot.read(from:)).sorted { $0.createdAt > $1.createdAt }
    }

    /// Creates a snapshot of every data container the guest owns.
    /// Returns nil (and records why) when the free-space guard trips:
    /// a snapshot needs its own size x 1.5 free (F5 rule).
    @discardableResult
    static func createSnapshot(of app: LCAppModel) -> RafiSignSnapshot? {
        guard let bundleID = app.appInfo.bundleIdentifier() else { return nil }
        RafiSignPaths.ensureDirs()
        let containers = app.appInfo.containers.filter { !$0.folderName.isEmpty }
        let totalSize = containers.reduce(Int64(0)) { $0 + directorySize($1.containerURL) }
        guard freeSpace() > Int64(Double(totalSize) * 1.5) else {
            RafiSignHistory.record(kind: "snapshot", outcome: "refused", detail: "\(bundleID): free-space guard")
            return nil
        }
        let stamp = DateFormatter()
        // W8: second resolution — minute-resolution names collided
        // for two snapshots inside one minute and the second copy
        // failed into the existing directory.
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let dir = RafiSignPaths.snapshotsDir
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent(stamp.string(from: Date()), isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for container in containers {
                let dest = dir.appendingPathComponent(container.folderName, isDirectory: true)
                if fm.fileExists(atPath: container.containerURL.path) {
                    try fm.copyItem(at: container.containerURL, to: dest)
                }
            }
        } catch {
            RafiSignHistory.record(kind: "snapshot", outcome: "failed", detail: "\(bundleID): \(error.localizedDescription)")
            return nil
        }
        var snapshot = RafiSignSnapshot(bundleID: bundleID, directory: dir, createdAt: Date(),
                                        sizeBytes: totalSize, pinned: false,
                                        containerFolders: containers.map(\.folderName))
        snapshot.writeManifest()
        RafiSignStats.bump("snapshots")
        RafiSignHistory.record(kind: "snapshot", outcome: "ok", detail: "\(bundleID) @ \(dir.lastPathComponent)")
        enforceRetention(for: bundleID)
        return snapshot
    }

    /// Retention (F5): keep the last 2 unpinned + at most 2 pinned.
    static func enforceRetention(for bundleID: String) {
        let all = snapshots(for: bundleID)
        let unpinned = all.filter { !$0.pinned }
        for extra in unpinned.dropFirst(keepUnpinned) {
            try? FileManager.default.removeItem(at: extra.directory)
        }
        let pinned = all.filter { $0.pinned }
        for extra in pinned.dropFirst(maxPinned) {
            var copy = extra
            copy.pinned = false
            copy.writeManifest()
        }
    }

    static func setPinned(_ snapshot: RafiSignSnapshot, pinned: Bool) {
        var copy = snapshot
        copy.pinned = pinned
        copy.writeManifest()
        enforceRetention(for: snapshot.bundleID)
    }

    static func delete(_ snapshot: RafiSignSnapshot) {
        try? FileManager.default.removeItem(at: snapshot.directory)
    }

    /// Restore: snapshot the CURRENT state first (so the restore is
    /// reversible), then put the snapshot's containers back.
    /// W8: the safety snapshot is a hard precondition — if it fails,
    /// the restore does NOT run (batch 1 deleted the live container
    /// anyway). Each container is staged beside its live folder and
    /// swapped in only once the copy is complete, so a failed copy
    /// leaves the live data untouched.
    @discardableResult
    static func restore(_ snapshot: RafiSignSnapshot, into app: LCAppModel) -> Bool {
        guard app.appInfo.bundleIdentifier() == snapshot.bundleID else { return false }
        guard createSnapshot(of: app) != nil else {
            RafiSignHistory.record(kind: "snapshot", outcome: "refused",
                                   detail: "restore \(snapshot.bundleID): safety snapshot failed, restore aborted")
            return false
        }
        let fm = FileManager.default
        do {
            for container in app.appInfo.containers where snapshot.containerFolders.contains(container.folderName) {
                let source = snapshot.directory.appendingPathComponent(container.folderName, isDirectory: true)
                guard fm.fileExists(atPath: source.path) else { continue }
                let live = container.containerURL
                let staging = live.deletingLastPathComponent()
                    .appendingPathComponent(live.lastPathComponent + ".rafisign-staging", isDirectory: true)
                if fm.fileExists(atPath: staging.path) {
                    try fm.removeItem(at: staging)
                }
                try fm.copyItem(at: source, to: staging)
                if fm.fileExists(atPath: live.path) {
                    try fm.removeItem(at: live)
                }
                try fm.moveItem(at: staging, to: live)
            }
        } catch {
            RafiSignHistory.record(kind: "snapshot", outcome: "failed", detail: "restore \(snapshot.bundleID): \(error.localizedDescription)")
            return false
        }
        RafiSignHistory.record(kind: "snapshot", outcome: "ok", detail: "restored \(snapshot.bundleID) @ \(snapshot.directory.lastPathComponent)")
        return true
    }
}

// MARK: - V2-2: guest clones

enum RafiSignClones {
    /// Clones a guest: copies its Applications folder under a new name,
    /// gives the copy a fresh data identity (new dataUUID, no inherited
    /// containers — upstream provisions a fresh container on first
    /// launch), and registers it in the shared model. The original is
    /// untouched. Returns the new model, or nil on failure.
    static func clone(_ app: LCAppModel) -> LCAppModel? {
        guard let bundleID = app.appInfo.bundleIdentifier(),
              let relative = app.appInfo.relativeBundlePath else { return nil }
        let fm = FileManager.default
        let source = LCPath.bundlePath.appendingPathComponent(relative)
        let baseName = (relative as NSString).deletingPathExtension
        var candidate = "\(baseName)-clone.app"
        var counter = 2
        while fm.fileExists(atPath: LCPath.bundlePath.appendingPathComponent(candidate).path) {
            candidate = "\(baseName)-clone\(counter).app"
            counter += 1
        }
        let dest = LCPath.bundlePath.appendingPathComponent(candidate)
        do {
            try fm.copyItem(at: source, to: dest)
        } catch {
            RafiSignHistory.record(kind: "clone", outcome: "failed", detail: "\(bundleID): \(error.localizedDescription)")
            return nil
        }
        // The copy carries the original's LCAppInfo.plist; rewrite the
        // identity fields before any model reads it.
        guard let cloneInfo = LCAppInfo(bundlePath: dest.path) else {
            try? fm.removeItem(at: dest)
            return nil
        }
        cloneInfo.dataUUID = UUID().uuidString
        cloneInfo.containerInfo = []
        cloneInfo.remark = "نسخة من \(app.appInfo.displayName() ?? bundleID)"
        // RafiSign 2.5.1 (W1 ①): backfill the relative bundle path.
        // This was the ONLY model-creation site that forgot it
        // (discovery sets it in LiveContainerSwiftUIApp, the install
        // sheet sets it in its apply stage); a clone launched in its
        // creation session therefore carried a nil path into the
        // multitask transport, which deleted the "selected" default
        // and detonated AppSceneViewController's init dictionary —
        // the 2.5.0 host crash (launch-crash-nil-diagnosis §1).
        cloneInfo.relativeBundlePath = candidate
        cloneInfo.save()
        let model = LCAppModel(appInfo: cloneInfo)
        DataManager.shared.model.apps.append(model)
        RafiSignStats.bump("clones")
        RafiSignHistory.record(kind: "clone", outcome: "ok", detail: "\(bundleID) -> \(candidate)")
        return model
    }

    // MARK: W5 (amendment A1) — clone presentation

    /// A clone is recognised structurally, by the folder name
    /// `clone(_:)` mints: `<base>-clone.app` is copy 1,
    /// `<base>-cloneN.app` is copy N. Nothing else in the tree
    /// creates such folders, so the pattern is the identity.
    static func cloneIndex(of appInfo: LCAppInfo) -> Int? {
        guard let relative = appInfo.relativeBundlePath else { return nil }
        let base = (relative as NSString).deletingPathExtension
        if base.hasSuffix("-clone") { return 1 }
        guard let marker = base.range(of: "-clone", options: .backwards) else { return nil }
        let digits = base[marker.upperBound...]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber }), let n = Int(digits), n >= 2 else { return nil }
        return n
    }

    static func isClone(_ appInfo: LCAppInfo) -> Bool { cloneIndex(of: appInfo) != nil }

    /// The original a clone belongs to: the sibling with the same
    /// bundle ID whose folder carries no clone suffix.
    static func original(of appInfo: LCAppInfo, among siblings: [LCAppModel]) -> LCAppModel? {
        guard isClone(appInfo), let bundleID = appInfo.bundleIdentifier() else { return nil }
        return siblings.first {
            $0.appInfo.bundleIdentifier() == bundleID && !isClone($0.appInfo)
        }
    }

    /// Every clone of an original, in copy order.
    static func clones(of appInfo: LCAppInfo, among siblings: [LCAppModel]) -> [LCAppModel] {
        guard !isClone(appInfo), let bundleID = appInfo.bundleIdentifier() else { return [] }
        return siblings
            .filter { $0.appInfo.bundleIdentifier() == bundleID && isClone($0.appInfo) }
            .sorted { (cloneIndex(of: $0.appInfo) ?? 0) < (cloneIndex(of: $1.appInfo) ?? 0) }
    }

    // The user's own name for a clone (the panel's rename row),
    // keyed by the clone's folder — the one identity a clone
    // keeps across launches. Stored beside the guest-source
    // records (UserDefaults.standard), never inside the bundle.
    private static func customNameKey(for appInfo: LCAppInfo) -> String? {
        guard let relative = appInfo.relativeBundlePath else { return nil }
        return "RafiSignCloneName.\(relative)"
    }

    static func customName(for appInfo: LCAppInfo) -> String? {
        guard let key = customNameKey(for: appInfo) else { return nil }
        let value = UserDefaults.standard.string(forKey: key)
        return (value?.isEmpty == false) ? value : nil
    }

    static func setCustomName(_ name: String?, for appInfo: LCAppInfo) {
        guard let key = customNameKey(for: appInfo) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }

    /// The name every list surface shows: a clone reads
    /// «<الأصل> — نسخة N» (or the user's own name for it); an
    /// original reads its own name. 2.5.0 showed all three of
    /// Rafi's YouTubes as bare «YouTube».
    static func presentationName(for appInfo: LCAppInfo, among siblings: [LCAppModel]) -> String {
        let own = appInfo.displayName() ?? appInfo.bundleIdentifier() ?? "?"
        guard let index = cloneIndex(of: appInfo) else { return own }
        if let custom = customName(for: appInfo) { return custom }
        let originalName = original(of: appInfo, among: siblings)?.appInfo.displayName() ?? own
        return "\(originalName) — نسخة \(index)"
    }

    /// The remark `clone(_:)` mints («نسخة من X») — the banner
    /// suppresses exactly this string on a clone's row, because
    /// the derived name already says it; a remark the user wrote
    /// himself is never touched.
    static func mintedRemark(for appInfo: LCAppInfo, among siblings: [LCAppModel]) -> String? {
        guard isClone(appInfo) else { return nil }
        let originalName = original(of: appInfo, among: siblings)?.appInfo.displayName()
            ?? appInfo.displayName() ?? ""
        return "نسخة من \(originalName)"
    }

    /// W5/A1 grouping: the list's presentation order — each
    /// original keeps its sorted place and its clones move to
    /// directly beneath it (in copy order), so one app reads as
    /// ONE group whatever the sort. A clone whose original is
    /// not in the set (search filtering, a hidden original)
    /// keeps its own place; it is still badged and named as a
    /// copy by the banner.
    static func groupedForPresentation(_ apps: [LCAppModel]) -> [LCAppModel] {
        var emitted = Set<ObjectIdentifier>()
        var result: [LCAppModel] = []
        for app in apps {
            if isClone(app.appInfo), original(of: app.appInfo, among: apps) != nil {
                continue // emitted with its original's group below
            }
            guard emitted.insert(ObjectIdentifier(app)).inserted else { continue }
            result.append(app)
            for clone in clones(of: app.appInfo, among: apps)
            where emitted.insert(ObjectIdentifier(clone)).inserted {
                result.append(clone)
            }
        }
        return result
    }
}
