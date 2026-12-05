import SwiftUI

@main
struct RafiPanelApp: App {
    @StateObject private var store = PanelStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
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
