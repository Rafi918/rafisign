import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: PanelStore

    var body: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label("الرئيسية", systemImage: "house.fill")
                }
            PowerView()
                .tabItem {
                    Label("الطاقة", systemImage: "bolt.fill")
                }
            JobsView()
                .tabItem {
                    Label("الوظائف", systemImage: "checklist")
                }
            NetworkView()
                .tabItem {
                    Label("الشبكة", systemImage: "wifi")
                }
            ClipboardView()
                .tabItem {
                    Label("الحافظة", systemImage: "clipboard")
                }
            SettingsView()
                .tabItem {
                    Label("الإعدادات", systemImage: "gearshape.fill")
                }
        }
        .tint(Theme.palm)
        .task {
            // Auto-refresh every 30 s while the app is open.
            await store.autoRefreshLoop()
        }
    }
}
