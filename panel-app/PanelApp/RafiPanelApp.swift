import SwiftUI

@main
struct RafiPanelApp: App {
    @StateObject private var store = PanelStore()
    // Agent mode lives at the app root (1.3.2): owned by the settings
    // view before, the controller — and with it the running WDA
    // server — could be deallocated by a view teardown mid-session.
    @StateObject private var agentMode = AgentModeController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(agentMode)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                // The palette is light-only (ivory surfaces, ink text).
                // Without this, a device in Dark Mode renders system
                // chrome — large nav titles, placeholders, tab bar —
                // in white/light tints on the ivory background and the
                // headings become unreadable (device screenshots,
                // 2026-12-05). Pin the whole app to light appearance.
                .preferredColorScheme(.light)
        }
    }
}
