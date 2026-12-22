//
//  RafiSignGuestRefresh.swift
//  RafiSign 2.6.2 — renewal execution moved into the SideStore
//  guest (device-proven defect, 2026-12-07).
//
//  Why this file exists: through 2.6.1 every renewal funnel
//  (the «جدّد الشهادة هسه» button, the repair screen, the
//  watchdog, the «تجديد التطبيقات» shortcut) executed through
//  the embedded SideStore's RefreshAllAppsIntent, driven
//  in-process inside the LiveProcess guest. On Rafi's device
//  that path renewed ONLY the host app — RafiPanel and YouTube
//  never moved — while opening SideStore itself and tapping
//  Refresh All renewed everything (his own A/B test, same
//  evening). The intent path is structurally incapable of the
//  full job in the combined app:
//
//    - RefreshAllAppsIntent.perform() races the whole refresh
//      against a 27-second deadline, then calls
//      requestToContinueInForeground() — a system-intent
//      continuation that cannot succeed when the intent is
//      invoked in-process by our own XPC handler (2.5.6), in a
//      guest with no foreground to continue into. The funnel
//      therefore hears "finished/failed" at ~27 s while the
//      detached BackgroundRefreshAppsOperation is still
//      mid-flight, and a headless host is suspended soon after,
//      taking the extension process (and the operation) down.
//    - The operation itself runs every app's pipeline
//      CONCURRENTLY (PipelineRunner's task group), including
//      the host's own record (altstoreAppID is hooked to
//      com.kdt.livecontainer — the host). The host's install
//      terminates the executor process tree; upstream's own
//      beginInstallationHandler treats the self-app's install
//      as the end of the operation. Whatever is still in
//      flight at that moment is abandoned, and the fetch's
//      "self last" ordering does not serialize anything
//      against a concurrent pipeline.
//
//  The manual operation has neither defect: My Apps'
//  refresh-all (fetchAppsForRefreshingAll +
//  AppManager.refresh with a presenter) runs in the fully
//  launched guest, with no deadline and no extension
//  lifecycle, and runs to completion for every ledger app.
//  2.6.2 therefore executes renewals THERE:
//
//    1. The funnel (RafiSignHealth.attemptRefresh, or the
//       shortcut consumer below) plants a ONE-SHOT request in
//       the app-group defaults — the suite the guest reads —
//       and opens the builtin SideStore guest.
//    2. The guest's MyAppsViewController hook (SideStoreHooks.m,
//       classic mode only) consumes a fresh request once and
//       sends the controller its own refreshAllApps: action —
//       SideStore's own full-refresh operation, unmodified.
//    3. The verdict stays where 2.5.7 put it: the pending
//       marker is judged at the next host launch, fail-closed.
//       2.6.2 adds the per-app ledger snapshot (below) to the
//       marker, so the launch verdict records WHICH apps moved
//       and which did not — a partial renewal is on the
//       record per app, never a blanket line.
//

import Foundation
import SQLite3
import SwiftUI

/// Read-only snapshots of the embedded SideStore's own ledger
/// (its CoreData store), taken from the host. The store file
/// lives in the shared app-group container
/// (…/Database/SideStore.sqlite) — the same container the host
/// already shares with the guest. Reads happen only while the
/// guest is not running (before the funnel opens it; at the
/// host's next launch, for the verdict), and the store is
/// always read from a private COPY so a hot WAL can never be
/// disturbed and a locked or unreadable store simply yields
/// nil — every caller falls back to the pre-2.6.2 behaviour.
enum RafiSignLedgerExpiry {

    /// bundleIdentifier (bare, as the ledger records it) →
    /// profile expiration date, for the ledger's ACTIVE apps.
    /// nil when the store cannot be read at all.
    static func snapshot() -> [String: Date]? {
        guard let storeURL = storeFileURL() else {
            RafiSignLog.line("ledger snapshot: nil (store file not found in app-group Database)")
            return nil
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory
            .appendingPathComponent("RafiSignLedgerRead-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            RafiSignLog.line("ledger snapshot: nil (temp dir failed)")
            return nil
        }
        defer { try? fm.removeItem(at: work) }

        // Copy the store and its WAL companions: opening the
        // copy lets SQLite replay the journal without ever
        // touching the guest's files.
        let copyURL = work.appendingPathComponent(storeURL.lastPathComponent)
        do {
            try fm.copyItem(at: storeURL, to: copyURL)
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: storeURL.path + suffix)
                if fm.fileExists(atPath: sidecar.path) {
                    try? fm.copyItem(at: sidecar, to: URL(fileURLWithPath: copyURL.path + suffix))
                }
            }
        } catch {
            RafiSignLog.line("ledger snapshot: nil (store copy failed)")
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open(copyURL.path, &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            RafiSignLog.line("ledger snapshot: nil (sqlite open failed)")
            return nil
        }
        defer { sqlite3_close(db) }

        // The entity table and the columns this reader depends
        // on, verified against the live schema — a future
        // SideStore model change degrades to nil, never to a
        // wrong verdict.
        var columns: Set<String> = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(ZINSTALLEDAPP)", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 1) {
                columns.insert(String(cString: c))
            }
        }
        sqlite3_finalize(stmt)
        guard columns.contains("ZBUNDLEIDENTIFIER"), columns.contains("ZEXPIRATIONDATE") else {
            RafiSignLog.line("ledger snapshot: nil (ZINSTALLEDAPP schema unexpected: \(columns.sorted().joined(separator: ",")))")
            return nil
        }

        var sql = "SELECT ZBUNDLEIDENTIFIER, ZEXPIRATIONDATE FROM ZINSTALLEDAPP"
        if columns.contains("ZISACTIVE") { sql += " WHERE ZISACTIVE = 1" }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else {
            RafiSignLog.line("ledger snapshot: nil (query prepare failed)")
            return nil
        }
        defer { sqlite3_finalize(query) }

        var result: [String: Date] = [:]
        while sqlite3_step(query) == SQLITE_ROW {
            guard let cID = sqlite3_column_text(query, 0) else { continue }
            let bundleID = String(cString: cID)
            let raw = sqlite3_column_double(query, 1)
            guard !bundleID.isEmpty, raw > 0 else { continue }
            // CoreData timestamps are seconds past the 2001
            // reference date.
            result[bundleID] = Date(timeIntervalSinceReferenceDate: raw)
        }
        return result
    }

    /// 2.6.6: the store half of the ONE live-session definition
    /// (certificate in keychain + active free Team + active
    /// Account — Gate A in RafiBootHandoverImport.m is the other
    /// reader). nil = store unreadable/schema unexpected, which
    /// callers must read as "liveness unprovable", never as dead.
    struct SessionState {
        var activeFreeTeam: Bool
        var activeAccount: Bool
        var teamRows: Int
        var accountRows: Int
    }

    static func sessionState() -> SessionState? {
        guard let storeURL = storeFileURL() else {
            RafiSignLog.line("session state: nil (store file not found)")
            return nil
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory
            .appendingPathComponent("RafiSignSessionRead-\(UUID().uuidString)", isDirectory: true)
        do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch { return nil }
        defer { try? fm.removeItem(at: work) }
        let copyURL = work.appendingPathComponent(storeURL.lastPathComponent)
        do {
            try fm.copyItem(at: storeURL, to: copyURL)
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: storeURL.path + suffix)
                if fm.fileExists(atPath: sidecar.path) {
                    try? fm.copyItem(at: sidecar, to: URL(fileURLWithPath: copyURL.path + suffix))
                }
            }
        } catch {
            RafiSignLog.line("session state: nil (store copy failed)")
            return nil
        }
        var db: OpaquePointer?
        guard sqlite3_open(copyURL.path, &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            RafiSignLog.line("session state: nil (sqlite open failed)")
            return nil
        }
        defer { sqlite3_close(db) }

        func columns(of table: String) -> Set<String> {
            var cols: Set<String> = []
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK,
                  let stmt else { return cols }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 1) { cols.insert(String(cString: c)) }
            }
            sqlite3_finalize(stmt)
            return cols
        }
        func count(_ sql: String) -> Int? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return Int(sqlite3_column_int(stmt, 0))
        }
        let teamCols = columns(of: "ZTEAM")
        let accountCols = columns(of: "ZACCOUNT")
        guard teamCols.contains("ZISACTIVETEAM"), teamCols.contains("ZTYPE"),
              accountCols.contains("ZISACTIVEACCOUNT") else {
            RafiSignLog.line("session state: nil (ZTEAM/ZACCOUNT schema unexpected team=\(teamCols.sorted().joined(separator: ",")) account=\(accountCols.sorted().joined(separator: ",")))")
            return nil
        }
        // ALTTeamType.free = 3 (1 = organization; pre-2.6.9 bug).
        guard let teams = count("SELECT COUNT(*) FROM ZTEAM"),
              let freeActive = count("SELECT COUNT(*) FROM ZTEAM WHERE ZISACTIVETEAM = 1 AND ZTYPE = 3"),
              let accounts = count("SELECT COUNT(*) FROM ZACCOUNT"),
              let activeAccounts = count("SELECT COUNT(*) FROM ZACCOUNT WHERE ZISACTIVEACCOUNT = 1")
        else {
            RafiSignLog.line("session state: nil (count query failed)")
            return nil
        }
        return SessionState(activeFreeTeam: freeActive > 0, activeAccount: activeAccounts > 0,
                            teamRows: teams, accountRows: accounts)
    }

    private static func storeFileURL() -> URL? {
        guard let groupID = LCSharedUtils.appGroupID(), !groupID.isEmpty, groupID != "Unknown",
              let container = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: groupID)
        else { return nil }
        let dir = container.appendingPathComponent("Database", isDirectory: true)
        for name in ["SideStore.sqlite", "AltStore.sqlite"] {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        // Unknown future name: any store file in the directory.
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
           let any = contents.first(where: { $0.hasSuffix(".sqlite") }) {
            return dir.appendingPathComponent(any)
        }
        return nil
    }
}

/// The one-shot request channel between the host funnels and
/// the SideStore guest, plus the consumer for requests the
/// «تجديد التطبيقات» shortcut plants (its intent runs in the
/// host process and can only leave a flag — the host acts on
/// it at the next foreground/launch, below).
enum RafiSignGuestRefresh {

    /// App-group defaults key the guest hook consumes.
    static let oneShotKey = "RafiSignGuestRefreshRequest"
    /// Host standard-defaults key the shortcut intent plants
    /// (SideStoreSupport's performIntentRefresh, 2.6.2).
    static let shortcutFlagKey = "RafiSignShortcutRefreshRequestedAt"
    /// A planted request older than this is a forgotten trip,
    /// not a continuation (the VPN round-trip's box, reused).
    static let requestTimeBox: TimeInterval = 15 * 60

    /// Plants the one-shot request the guest's My Apps hook
    /// consumes. Written to the app-group suite — the suite
    /// LCUtils.appGroupUserDefault wraps and the guest reads
    /// with the same app-group ID.
    static func plantOneShotRequest(source: String) {
        let request: [String: Any] = [
            "at": Date().timeIntervalSince1970,
            "source": source,
            "id": UUID().uuidString,
        ]
        LCUtils.appGroupUserDefault.set(request, forKey: oneShotKey)
    }

    /// Consumes a shortcut-planted request, if one is standing
    /// and fresh: snapshots the ledger into the standing
    /// verification marker (the intent's prelude planted it),
    /// plants the guest one-shot, and opens the guest — the
    /// same execution an in-app attempt performs. Returns true
    /// when a guest launch was triggered, so the launch pass
    /// can stand the watchdog down for this launch (a renewal
    /// is already in flight; a second one would race it).
    @MainActor
    static func consumeShortcutRequestIfNeeded() -> Bool {
        let plantedAt = UserDefaults.standard.double(forKey: shortcutFlagKey)
        guard plantedAt > 0 else { return false }
        let age = Date().timeIntervalSince1970 - plantedAt
        guard age >= 0, age < requestTimeBox else {
            UserDefaults.standard.removeObject(forKey: shortcutFlagKey)
            RafiSignHistory.record(kind: "refresh-request", outcome: "dropped",
                                   detail: "shortcut: timestamp outside 15-minute window")
            return false
        }
        // The intent prelude proved the tunnel when the shortcut
        // ran, but consumption can land minutes later — if the
        // tunnel has dropped since, leave the flag standing (it
        // expires on its own time box, and a later foreground
        // inside the box can still consume it) rather than open
        // the guest into a refresh that cannot reach Apple's
        // servers. The check is the same synchronous scan
        // attemptRefresh gates on.
        guard RafiSignTunnelCheck.isTunnelUp() else { return false }
        UserDefaults.standard.removeObject(forKey: shortcutFlagKey)
        if let snapshot = RafiSignLedgerExpiry.snapshot() {
            RafiSignHealth.attachLedgerSnapshotToPendingMarker(snapshot)
        }
        plantOneShotRequest(source: "shortcut")
        RafiSignHistory.record(kind: "refresh-request", outcome: "guest-launched",
                               detail: "shortcut: renewal handed to the SideStore guest (full-refresh operation)")
        LCUtils.openSideStore()
        return true
    }
}
