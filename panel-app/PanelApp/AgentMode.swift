import SwiftUI
import Darwin
import WebDriverAgentLib

/// وضع التحكم بالآيفون — agent mode (panel 1.3.0+; crash-fixed in 1.3.2).
///
/// When the toggle is ON, the panel boots an embedded WebDriverAgent
/// server (FBWebServer from the vendored WebDriverAgentLib) inside its
/// own process. A driver on the home LAN (Kali) can then read the
/// screen and send taps / swipes / typing to the whole device:
///   GET  /status                 → server liveness + version
///   POST /session                → open a control session
///   GET  /session/:id/screenshot → base64 PNG of the current screen
///   POST /session/:id/wda/tap    → coordinate tap
/// When OFF, nothing is started and the panel behaves exactly as 1.2.1:
/// WebDriverAgentLib is weak-linked and the bundled XCTest stack is
/// embed-only (link: false), so the OFF path cannot break app launch
/// (see project.yml and INTEGRATION-REPORT.md §9).
///
/// The start sequence mirrors the official WebDriverAgentRunner test
/// (WebDriverAgentRunner/UITestingUITests.m at v16.15.3): same
/// FBConfiguration setup, then `FBWebServer.startServing()` — with ONE
/// extra step in front of it, added in 1.3.2: the XCTest daemon
/// session must be initiated first (see start()). 1.3.1 skipped it and
/// crashed the instant the toggle was tapped: startHTTPServer touches
/// [XCUIDevice localDevice] for its ServerURLHere log line, XCUIDevice
/// initialization demands an XCTRunnerDaemonSession, and a normally
/// launched app has none, so +[XCTRunnerDaemonSession sharedSession]
/// asserted (device crash log 2026-12-06 16:56, incident
/// CDC410ED-711E-4075-A547-F386E62E1047; AGENTMODE-CRASH-REPORT.md).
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
    /// True while the daemon session is being initiated (the toggle is
    /// ON but the server is not up yet).
    @Published private(set) var isStarting = false
    @Published private(set) var lastError: String?

    private var server: FBWebServer?
    private var serverThread: Thread?
    /// Bumped on every start/stop so a late daemon-session completion
    /// (or an expired watchdog) from a superseded attempt is ignored.
    private var startGeneration = 0
    private var startWatchdog: DispatchWorkItem?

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
        guard server == nil, !isStarting else { return }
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

        // 1.3.2 — the step whose absence crashed 1.3.1: initiate the
        // XCTest daemon session BEFORE the server starts. A UI-test
        // runner receives this session from its host (Xcode /
        // testmanagerd); a normal app must ask the on-device
        // testmanagerd itself, via XCTestCore's own initiation API
        // (see FBWebServer.fb_startSharedDaemonSession). Only when a
        // session exists may the server start: its very first
        // XCUIDevice touch would otherwise trip +sharedSession's
        // assertion and abort the process. Initiation is one-shot
        // per process, so a failed attempt is reported — with the
        // raw error, for diagnosis — instead of retried.
        isStarting = true
        startGeneration += 1
        let generation = startGeneration

        // Watchdog: if the daemon never answers, fail the attempt
        // instead of leaving the toggle spinning forever. (The
        // one-shot initiation stays spent; a late success still
        // leaves a session behind, and the next start() then finds
        // it via the sharedSessionIfInitiated peek and starts
        // immediately.)
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.isStarting, self.startGeneration == generation else { return }
            self.isStarting = false
            self.lastError = "انتهت مهلة بدء جلسة التحكم — إذا ما اشتغل بعد إعادة المحاولة، أعد تشغيل التطبيق"
        }
        startWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: watchdog)

        FBWebServer.fb_startSharedDaemonSession { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.isStarting, self.startGeneration == generation else { return }
                self.startWatchdog?.cancel()
                self.startWatchdog = nil
                self.isStarting = false
                if let error {
                    // The raw domain/code ride along in the message:
                    // they are the discriminating evidence if the
                    // on-device testmanagerd refuses the session.
                    let nsError = error as NSError
                    self.lastError = "تعذّر بدء جلسة التحكم بالآيفون: \(nsError.localizedDescription) [\(nsError.domain) \(nsError.code)] — أعد تشغيل التطبيق وحاول مرة ثانية"
                    return
                }
                self.startServer()
            }
        }
    }

    /// Boots the WDA server on its dedicated thread. Only called once
    /// a daemon session exists (see start()).
    private func startServer() {
        guard server == nil else { return }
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
        if isStarting {
            // Cancel the pending start: the generation bump makes the
            // daemon-session completion (and the watchdog) no-ops when
            // they land. The one-shot initiation itself cannot be
            // un-spent; if it later succeeds, the session simply sits
            // ready for the next start().
            startGeneration += 1
            startWatchdog?.cancel()
            startWatchdog = nil
            isStarting = false
            return
        }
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

/// The الإعدادات card for agent mode. The controller is owned by the
/// app root (RafiPanelApp, as an @StateObject injected into the
/// environment) — 1.3.2 moved it off this view: as a view-owned
/// @StateObject it could be deallocated when the settings view was
/// torn down, and its deinit stops the server mid-session.
struct AgentModeSection: View {
    @EnvironmentObject private var controller: AgentModeController

    var body: some View {
        PanelCard(title: "وضع التحكم بالآيفون", systemImage: "antenna.radiowaves.left.and.right") {
            Toggle(isOn: Binding(
                get: { controller.isRunning || controller.isStarting },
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

            if controller.isStarting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("جاري بدء جلسة التحكم...")
                        .font(.subheadline)
                        .foregroundStyle(Theme.softInk)
                }
            }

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
