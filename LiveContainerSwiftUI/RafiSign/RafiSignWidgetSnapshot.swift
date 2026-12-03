//
//  RafiSignWidgetSnapshot.swift
//  RafiSign 2.5.0 (B3-6) — the home-screen widget's data feed.
//
//  The widget extension renders ONLY what is published here: on
//  every RafiSignHealth evaluation, the report's certificate facts
//  (expiry, days, ladder tier) plus the most recent guest's name
//  and launch URL are written into the app-group suite the host
//  itself resolves (LCSharedUtils.appGroupID — the same suite the
//  host's shared defaults live in), and the widget timelines are
//  reloaded. One source of truth: the widget shows the same
//  evaluation the B3-5 health pill shows, never a second reading.
//

import Foundation
import WidgetKit

enum RafiSignWidgetSnapshot {
    /// Must match RafiSignWidgetStore.snapshotKey in the widget.
    static let key = "RafiSignWidgetSnapshot.v1"

    static func publish(report: RafiSignHealthReport, apps: [LCAppModel]) {
        guard let defaults = UserDefaults(suiteName: LCSharedUtils.appGroupID()) else { return }
        var dict: [String: Any] = [
            "tier": report.tier.rawValue,
            "writtenAt": Date().timeIntervalSince1970,
        ]
        if let days = report.daysRemaining { dict["daysRemaining"] = days }
        if let expiry = report.expiry { dict["expiry"] = expiry.timeIntervalSince1970 }
        // The most recent guest, by the same lastLaunched stamp
        // and the same launch-URL builder the quick actions use —
        // no second recency or URL logic that could drift.
        if let recent = apps
            .filter({ $0.appInfo.lastLaunched != nil })
            .max(by: { ($0.appInfo.lastLaunched ?? .distantPast) < ($1.appInfo.lastLaunched ?? .distantPast) }),
           let name = recent.appInfo.displayName(),
           let url = RafiSignQuickActions.launchURL(for: recent) {
            dict["guestName"] = name
            dict["guestURL"] = url.absoluteString
        }
        defaults.set(dict, forKey: key)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
