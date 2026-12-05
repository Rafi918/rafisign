import SwiftUI
import Darwin
import WebDriverAgentLib

/// وضع التحكم بالآيفون — agent mode (PROOF OF CONCEPT, panel 1.3.0 staging).
///
/// When the toggle is ON, the panel boots an embedded WebDriverAgent
/// server (FBWebServer from the vendored WebDriverAgentLib) inside its
/// own process. A driver on the home LAN (Kali) can then read the
/// screen and send taps / swipes / typing to the whole device:
///   GET  /status                 → server liveness + version
///   POST /session                → open a control session
///   GET  /session/:id/screenshot → base64 PNG of the current screen
///   POST /session/:id/wda/tap    → coordinate tap
/// When OFF, nothing is started and the panel behaves exactly as 1.2.1
/// (XCTest is weak-linked precisely so the OFF path cannot break app
/// launch — see Vendor/WebDriverAgent/Package.swift).
///
/// The start sequence mirrors the official WebDriverAgentRunner test
/// (WebDriverAgentRunner/UITestingUITests.m at v16.15.3): same
/// FBConfiguration setup, then `FBWebServer.startServing()`.
///
/// ⚠️ startServing() BLOCKS its caller and spins the *main* run loop
/// until stopServing() (FBWebServer.m, v16.15.3). We call it from a
/// dedicated thread; whether that main-run-loop spin is safe from a
/// secondary thread on iOS 27.2.1 is the PoC's #1 open runtime question
/// (INTEGRATION-REPORT.md). The server also only lives while the panel
/// is in the foreground — backgrounding or locking the phone suspends
/// the app and the server with it.
final class AgentModeController: NSObject, ObservableObject, FBWebServerDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var lastError: String?

    private var server: FBWebServer?
    private var serverThread: Thread?

    /// First port the server tries to bind (FBConfiguration's default
    /// binding range starts at 8100; the server takes the first free
    /// port from there if 8100 is taken).
    var serverPort: Int {
        Int(FBConfiguration.sharedInstance.bindingPortRange.location)
    }

    /// LAN address a driver should point at, e.g. http://192.168.0.x:8100
    var serverURLString: String {
        "http://\(Self.wifiIPAddress() ?? "127.0.0.1"):\(serverPort)"
    }

    func start() {
        guard server == nil else { return }
        lastError = nil

        // Same one-time setup as the official runner's +setUp.
        // (FBDebugLogDelegateDecorator is deliberately skipped: it
        // decorates the XCTest log callback, which does not exist in a
        // host app.)
        let config = FBConfiguration.sharedInstance
        config.disableRemoteQueryEvaluation()
        config.configureDefaultKeyboardPreferences()
        config.disableApplicationUIInterruptionsHandling()
        config.disableScreenRecordings()
        config.disableScreenshots()

        let server = FBWebServer()
        server.delegate = self
        self.server = server
        isRunning = true

        let thread = Thread { [weak self] in
            server.startServing() // blocks until stopServing()
            DispatchQueue.main.async {
                guard let self, self.server === server else { return }
                self.server = nil
                self.serverThread = nil
                self.isRunning = false
            }
        }
        thread.name = "rafi.agentmode.wda"
        thread.qualityOfService = .userInitiated
        serverThread = thread
        thread.start()
    }

    func stop() {
        server?.stopServing()
    }

    deinit {
        server?.stopServing()
    }

    // MARK: - FBWebServerDelegate

    func webServerDidRequestShutdown(_ webServer: FBWebServer) {
        // The server itself asked to shut down (e.g. a driver called the
        // shutdown route) — mirror the runner's behaviour.
        webServer.stopServing()
    }

    func webServer(_ webServer: FBWebServer, didFailToStartWithError error: Error) {
        // Without this optional delegate method FBWebServer aborts the
        // process when no port in its range can be bound.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastError = "السيرفر ما اشتغل: \(error.localizedDescription)"
            self.isRunning = false
        }
    }

    // MARK: - LAN address

    /// The phone's Wi-Fi (en0) IPv4 address, for display only.
    static func wifiIPAddress() -> String? {
        var address: String?
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard String(cString: ptr.pointee.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            address = String(cString: host)
        }
        return address
    }
}

/// The الإعدادات card for agent mode. NOTE (PoC): the controller is
/// owned by this view via @StateObject; a production version should
/// hang it off the App or PanelStore so a tab switch can never
/// deallocate it mid-session.
struct AgentModeSection: View {
    @StateObject private var controller = AgentModeController()

    var body: some View {
        PanelCard(title: "وضع التحكم بالآيفون", systemImage: "antenna.radiowaves.left.and.right") {
            Toggle(isOn: Binding(
                get: { controller.isRunning },
                set: { $0 ? controller.start() : controller.stop() }
            )) {
                Text("وضع التحكم بالآيفون")
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
            }
            .tint(Theme.palm)

            Text("من يشتغل، اللوحة تفتح سيرفر تحكم من داخلها: الكالي على نفس شبكة البيت يكدر يقرأ شاشة الآيفون ويدوس ويكتب. اللوحة لازم تبقى مفتوحة بواجهة الجهاز طول ما التحكم شغال — إذا طلعت منها أو قفلت الشاشة يوقف السيرفر.")
                .font(.subheadline)
                .foregroundStyle(Theme.softInk)

            if controller.isRunning {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.palm)
                        Text("التحكم شغال هسه")
                            .font(.subheadline.bold())
                            .foregroundStyle(Theme.ink)
                    }
                    Text("عنوان السيرفر:")
                        .font(.caption)
                        .foregroundStyle(Theme.softInk)
                    Text(controller.serverURLString)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let error = controller.lastError {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(Theme.clay)
            }

            Text("تنبيه: السيرفر ما بيه رمز ولا حماية — أي جهاز على نفس الشبكة يكدر يتحكم بالآيفون وهو مفتوح. أطفئه من تخلص.")
                .font(.caption)
                .foregroundStyle(Theme.clay)
        }
    }
}
