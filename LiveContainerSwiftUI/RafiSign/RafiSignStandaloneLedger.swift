//
//  RafiSignStandaloneLedger.swift
//  RafiSign 2.5.0 — Wave C (canonical install system).
//
//  The host-side record of REAL (standalone) installs: apps the
//  canonical install sheet sent to the device's home screen through
//  the embedded installer. Apple's free-account quota is 3 apps;
//  RafiSign itself holds one slot permanently, so the quota counter
//  the sheet shows («التطبيقات الحقيقية: مستعمل N من 3») is
//  N = 1 (self) + ledger count.
//
//  Honest limit (share-sheet design §6): a host app cannot query
//  SpringBoard for what is actually installed, so this ledger — not
//  a live system query — is the counter's truth. It is written by
//  the sheet at apply time. A real app deleted outside RafiSign can
//  stale it; reconciliation happens in the apps list's real-apps
//  section (RafiSignRealAppsSection in RafiSignHomeViews.swift),
//  where the user removes an entry by hand — never by silently
//  "correcting" the count behind the user's back.
//

import Foundation
import UIKit

enum RafiSignStandaloneLedger {
    static let key = "RafiSignStandaloneLedger"
    /// Apple's free-account ceiling, RafiSign itself included.
    static let quota = 3

    struct Entry: Identifiable {
        var bundleID: String
        var name: String
        var installedAt: Date
        var id: String { bundleID }

        var dict: [String: Any] {
            ["bundleID": bundleID, "name": name, "installedAt": installedAt.timeIntervalSince1970]
        }

        init(bundleID: String, name: String, installedAt: Date) {
            self.bundleID = bundleID; self.name = name; self.installedAt = installedAt
        }

        init?(dict: [String: Any]) {
            guard let bundleID = dict["bundleID"] as? String,
                  let name = dict["name"] as? String,
                  let at = dict["installedAt"] as? TimeInterval else { return nil }
            self.bundleID = bundleID; self.name = name
            self.installedAt = Date(timeIntervalSince1970: at)
        }
    }

    static func entries() -> [Entry] {
        let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        return raw.compactMap(Entry.init(dict:))
    }

    /// Slots used against Apple's quota: RafiSign itself always
    /// holds the first one (F0's hard pin states the same fact for
    /// routing; this is the quota side of it).
    static var usedSlots: Int { 1 + entries().count }
    static var remainingSlots: Int { max(0, quota - usedSlots) }
    static var isFull: Bool { remainingSlots == 0 }

    static func contains(bundleID: String) -> Bool {
        entries().contains { $0.bundleID == bundleID }
    }

    static func entry(for bundleID: String) -> Entry? {
        entries().first { $0.bundleID == bundleID }
    }

    /// Records a real install at apply time. Re-recording the same
    /// bundle ID is the install-over case: the entry is refreshed
    /// (name/date), never duplicated — Apple will not hold two
    /// copies of one bundle ID, and neither will the ledger.
    static func record(bundleID: String, name: String, icon: UIImage?) {
        var all = entries()
        all.removeAll { $0.bundleID == bundleID }
        all.append(Entry(bundleID: bundleID, name: name, installedAt: Date()))
        UserDefaults.standard.set(all.map(\.dict), forKey: key)
        if let icon, let data = icon.pngData() {
            try? data.write(to: iconURL(for: bundleID), options: .atomic)
        }
    }

    static func remove(bundleID: String) {
        let all = entries().filter { $0.bundleID != bundleID }
        UserDefaults.standard.set(all.map(\.dict), forKey: key)
        try? FileManager.default.removeItem(at: iconURL(for: bundleID))
    }

    static func icon(for bundleID: String) -> UIImage? {
        guard let data = try? Data(contentsOf: iconURL(for: bundleID)) else { return nil }
        return UIImage(data: data)
    }

    private static func iconURL(for bundleID: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RafiSignStandaloneIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = bundleID.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return dir.appendingPathComponent(String(safe) + ".png")
    }
}
