//
//  RafiSignUpdateRollback.swift
//  RafiSign 2.5.0 (Wave E) — batch-3 B3-3: the rollback half of
//  catalog guest updates (the offer + in-place update half already
//  lived in RafiSignUpdates; this file is what an update can fall
//  back TO).
//
//  Before an update is routed, installOffer already takes the F5
//  data snapshot (W6: a failed snapshot aborts the update). This
//  file adds the bundle half the spec asks for: a plain folder
//  copy of the guest's .app, kept latest-1 per app, plus a pending
//  verification record. After the update installs:
//
//  - The guest's death-cause key is the failure witness. It is
//    CLEARED at routing time (fresh slate), so any cause present
//    afterwards was written by the NEW build's launch — the old
//    build's last cause can never frame it.
//  - A caps-ledger launch (noteLaunched) newer than the update,
//    with no death cause, is the success witness: tracking ends
//    and the backup is deleted — the offer exists only for a
//    failed FIRST launch, per the spec.
//  - Failure surfaces as a one-tap rollback offer (apps-list
//    header + the guest's own panel): staged bundle swap back to
//    the backup, the F5 data snapshot restored through the
//    existing restore path, and the F2 record's version put back.
//  - Seven days without either witness expires the tracking (the
//    student never launched the new build; nothing to judge).
//
//  Data preservation on the update itself is the install seam's
//  contract, verified in Wave C: replacing a guest adopts the same
//  dataUUID/container in place (LCAppModel.copy), so an in-place
//  update never moves the guest's data.
//

import Foundation

enum RafiSignUpdateRollback {
    private static let pendingKey = "RafiSignPendingUpdateCheck"
    private static let expiry: TimeInterval = 7 * 24 * 3600

    struct Pending {
        var bundleID: String
        var fromVersion: String
        var toVersion: String
        var installedAt: Date
        var snapshotName: String?   // F5 data snapshot directory name
        var failed: Bool
    }

    // MARK: Stores

    private static var pendingRaw: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: pendingKey) as? [String: [String: Any]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: pendingKey) }
    }

    static func pending(for bundleID: String) -> Pending? {
        guard let d = pendingRaw[bundleID], let from = d["from"] as? String,
              let to = d["to"] as? String, let at = d["at"] as? Double else { return nil }
        return Pending(bundleID: bundleID, fromVersion: from, toVersion: to,
                       installedAt: Date(timeIntervalSince1970: at),
                       snapshotName: d["snapshot"] as? String,
                       failed: d["failed"] as? Bool ?? false)
    }

    static func failure(for bundleID: String) -> Pending? {
        guard let p = pending(for: bundleID), p.failed, backupExists(for: bundleID) else { return nil }
        return p
    }

    /// The header card's read: the first tracked update whose new
    /// build failed its first launch, if any.
    static func firstFailure() -> Pending? {
        for bundleID in pendingRaw.keys.sorted() {
            if let f = failure(for: bundleID) { return f }
        }
        return nil
    }

    private static func backupDir(for bundleID: String) -> URL {
        RafiSignPaths.root.appendingPathComponent("UpdateBackups", isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
    }

    private static func backupExists(for bundleID: String) -> Bool {
        FileManager.default.fileExists(atPath: backupDir(for: bundleID).appendingPathComponent("app.app").path)
    }

    // MARK: Tracking (called from installOffer, before routing)

    /// Copies the guest's current .app as the rollback backup and
    /// plants the pending record. Best-effort by design: the F5
    /// data snapshot is the update's abort gate (W6); if the bundle
    /// copy cannot be made (free space), the update still proceeds
    /// and simply has no rollback offer — recorded, never silent.
    static func beginTracking(app: LCAppModel, offer: RafiSignUpdateOffer, snapshot: RafiSignSnapshot?) {
        guard let bundleID = app.appInfo.bundleIdentifier(),
              let bundlePath = app.appInfo.bundlePath() else { return }
        let fm = FileManager.default
        let dir = backupDir(for: bundleID)
        let source = URL(fileURLWithPath: bundlePath)
        let size = RafiSignSnapshots.directorySize(source)
        let free = (try? LCPath.docPath.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard free > Int64(Double(size) * 1.5) else {
            RafiSignHistory.record(kind: "update", outcome: "info",
                                   detail: "\(bundleID): bundle backup skipped (free-space guard), update proceeds without a rollback offer")
            return
        }
        do {
            if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) } // keep latest 1 per app
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: dir.appendingPathComponent("app.app"))
        } catch {
            RafiSignHistory.record(kind: "update", outcome: "info",
                                   detail: "\(bundleID): bundle backup failed (\(error.localizedDescription)), update proceeds without a rollback offer")
            return
        }
        // Fresh slate: any death cause written from now on belongs
        // to the new build.
        UserDefaults.lcShared().removeObject(forKey: "RafiSignGuestDeathCause.\(bundleID)")
        var raw = pendingRaw
        raw[bundleID] = ["from": offer.fromVersion, "to": offer.toVersion,
                         "at": Date().timeIntervalSince1970,
                         "snapshot": snapshot?.directory.lastPathComponent ?? "",
                         "failed": false]
        pendingRaw = raw
        RafiSignHistory.record(kind: "update", outcome: "info",
                               detail: "\(bundleID): rollback backup taken at \(offer.fromVersion) before update to \(offer.toVersion)")
    }

    // MARK: Verification sweep (launch pass + header appearance)

    static func evaluate(apps: [LCAppModel]) {
        for bundleID in Array(pendingRaw.keys) {
            guard let p = pending(for: bundleID) else { continue }
            let cause = UserDefaults.lcShared().string(forKey: "RafiSignGuestDeathCause.\(bundleID)")
            if cause != nil {
                if !p.failed {
                    var raw = pendingRaw
                    raw[bundleID]?["failed"] = true
                    pendingRaw = raw
                    RafiSignHistory.record(kind: "update", outcome: "failed",
                                           detail: "\(bundleID): first launch of \(p.toVersion) died (\(cause!)); rollback to \(p.fromVersion) offered")
                }
                continue
            }
            let launchedSince = RafiSignMultitaskCaps.onStage.contains {
                $0.bundleID == bundleID && $0.launchedAt > p.installedAt
            }
            if launchedSince {
                endTracking(bundleID: bundleID, deleteBackup: true)
                RafiSignHistory.record(kind: "update", outcome: "ok",
                                       detail: "\(bundleID): \(p.toVersion) launched clean; rollback backup released")
            } else if Date().timeIntervalSince(p.installedAt) > expiry {
                endTracking(bundleID: bundleID, deleteBackup: true)
                RafiSignHistory.record(kind: "update", outcome: "info",
                                       detail: "\(bundleID): update verification expired without a launch; rollback backup released")
            }
        }
    }

    // MARK: The offer's two actions

    /// One-tap rollback: staged bundle swap, data snapshot restore
    /// through the F5 path, F2 version put back. Refuses while the
    /// guest is provably running (its bundle folder is not swapped
    /// from under a live process).
    @discardableResult
    static func rollback(bundleID: String, apps: [LCAppModel]) -> Bool {
        guard let p = pending(for: bundleID),
              let app = apps.first(where: { $0.appInfo.bundleIdentifier() == bundleID }),
              let bundlePath = app.appInfo.bundlePath() else { return false }
        if #available(iOS 16.0, *) {
            let running = AppSceneViewController.liveGuestViewControllers()
                .contains { $0.bundleId == bundleID && $0.isAppRunning }
            if running {
                RafiSignHistory.record(kind: "update", outcome: "refused",
                                       detail: "\(bundleID): rollback refused while the guest is running")
                return false
            }
        }
        let fm = FileManager.default
        let live = URL(fileURLWithPath: bundlePath)
        let backupApp = backupDir(for: bundleID).appendingPathComponent("app.app")
        let parent = live.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(live.lastPathComponent + ".rafisign-rollback-staging", isDirectory: true)
        let aside = parent.appendingPathComponent(live.lastPathComponent + ".rafisign-rollback-old", isDirectory: true)
        do {
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            if fm.fileExists(atPath: aside.path) { try fm.removeItem(at: aside) }
            try fm.copyItem(at: backupApp, to: staging)
            // Swap with a way back: live -> aside, staging -> live,
            // and if the second move fails, aside -> live again.
            try fm.moveItem(at: live, to: aside)
            do {
                try fm.moveItem(at: staging, to: live)
            } catch {
                try? fm.moveItem(at: aside, to: live)
                throw error
            }
            try? fm.removeItem(at: aside)
        } catch {
            RafiSignHistory.record(kind: "update", outcome: "failed",
                                   detail: "\(bundleID): bundle rollback failed (\(error.localizedDescription))")
            return false
        }
        if let snapshotName = p.snapshotName,
           let snapshot = RafiSignSnapshots.snapshots(for: bundleID).first(where: { $0.directory.lastPathComponent == snapshotName }) {
            _ = RafiSignSnapshots.restore(snapshot, into: app)
        }
        if var record = RafiSignGuestSources.record(for: bundleID) {
            record.installedVersion = p.fromVersion
            RafiSignGuestSources.setRecord(record, for: bundleID)
        }
        UserDefaults.lcShared().removeObject(forKey: "RafiSignGuestDeathCause.\(bundleID)")
        endTracking(bundleID: bundleID, deleteBackup: true)
        RafiSignHistory.record(kind: "update", outcome: "ok",
                               detail: "\(bundleID): rolled back to \(p.fromVersion)")
        return true
    }

    /// The student declines the offer: tracking ends, backup goes.
    static func dismiss(bundleID: String) {
        endTracking(bundleID: bundleID, deleteBackup: true)
        RafiSignHistory.record(kind: "update", outcome: "info",
                               detail: "\(bundleID): rollback offer dismissed")
    }

    private static func endTracking(bundleID: String, deleteBackup: Bool) {
        var raw = pendingRaw
        raw.removeValue(forKey: bundleID)
        pendingRaw = raw
        if deleteBackup {
            try? FileManager.default.removeItem(at: backupDir(for: bundleID))
        }
    }
}
