import SwiftUI

@main
struct RafiPanelApp: App {
    @StateObject private var store = PanelStore()
    // Agent mode lives at the app root (1.3.2): owned by the settings
    // view before, the controller — and with it the running WDA
    // server — could be deallocated by a view teardown mid-session.
    // 1.4.0: the instance is the process-lifetime singleton
    // (AgentModeController.shared) — see the XPC lifetime law in
    // AgentMode.swift (crash 1FD90741, 2026-12-07).
    @StateObject private var agentMode = AgentModeController.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(agentMode)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                // Carbon×Volt is a dark-only identity (1.4.0): carbon
                // surfaces, cold-white text. Pin the whole app to dark
                // appearance so system chrome (nav titles, tab bar,
                // placeholders) renders in the matching scheme on any
                // device setting.
                .preferredColorScheme(.dark)
        }
    }
}
