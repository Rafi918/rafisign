//
//  RafiSignQuickActions.swift
//  RafiSign batch 1 — features-v2 V2-7, tier (a) ONLY: host quick
//  actions. (The guided home-screen icon wizard is v1.1 per the
//  candidate's own cost class — not built here.)
//
//  Dynamic UIApplicationShortcutItems on RafiSign's own icon list the
//  most recently launched guests; tapping one routes the guest's
//  launch URL through the same deep-link machinery as
//  livecontainer://livecontainer-launch, so caps, safe-launch and
//  every other gate still apply. Pure in-app code, no user setup.
//

import UIKit

enum RafiSignQuickActions {
    static let actionType = "me.dev-rafi.rafisign.launchGuest"
    static let maxItems = 4

    static func launchURL(for app: LCAppModel) -> URL? {
        guard let relative = app.appInfo.relativeBundlePath else { return nil }
        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "livecontainer-launch"
        // RafiSign batch 2 (B2-12): quick actions are shortcuts —
        // the guest opens already fullscreen, no window stage.
        components.queryItems = [
            URLQueryItem(name: "bundle-name", value: relative),
            URLQueryItem(name: "rafisign-fullscreen", value: "1"),
        ]
        return components.url
    }

    /// Rebuilds the dynamic shortcut items from the last-used guests.
    /// Called after launch (AppDelegate clears shortcutItems at
    /// didFinishLaunching, so this runs from the post-init task).
    static func refresh(apps: [LCAppModel]) {
        let recent = apps
            .filter { $0.appInfo.lastLaunched != nil }
            .sorted { ($0.appInfo.lastLaunched ?? .distantPast) > ($1.appInfo.lastLaunched ?? .distantPast) }
            .prefix(maxItems)
        let items = recent.compactMap { app -> UIApplicationShortcutItem? in
            guard let url = launchURL(for: app) else { return nil }
            return UIApplicationShortcutItem(
                type: actionType,
                localizedTitle: app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Guest",
                localizedSubtitle: "شغّل داخل RafiSign",
                icon: nil,
                userInfo: ["url": url.absoluteString as NSString]
            )
        }
        UIApplication.shared.shortcutItems = items
    }

    /// Routes a tapped quick action. Returns true when it was ours.
    @discardableResult
    static func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        guard shortcutItem.type == actionType,
              let urlString = shortcutItem.userInfo?["url"] as? String,
              let url = URL(string: urlString) else { return false }
        DataManager.shared.model.selectedTab = .apps
        DataManager.shared.model.deepLink = url
        return true
    }
}
