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
///
/// 1.4.0 — XPC LIFETIME LAW (device crash 2026-12-07 00:12, incident
/// 1FD90741-E04F-4B10-BE28-599ED34945DD, ~3.5 s after launch):
/// EXC_BREAKPOINT in _xpc_api_misuse ← -[OS_xpc_connection
/// _xref_dispose] on the com.apple.dt.testmanagerd.runner queue — the
/// daemon session's XPC connection was disposed while an async reply
/// was still outstanding. The dispose itself happens INSIDE
/// XCTestCore's own connection management (neither this file nor the
/// vendored FBWebServer category ever disposes, invalidates, or ends
/// the daemon session — fb_startSharedDaemonSession only initiates;
/// FBWebServer.stopServing kills the FBSession and stops HTTP, it
/// never touches the XPC connection). Containment at this layer is
/// therefore absolute retention + zero teardown triggers:
///   1. This controller is a process-lifetime singleton (see
///      `shared`); it is never deallocated. Every FBWebServer instance
///      ever created is likewise retained for the process lifetime
///      (see `retiredServers`) — our code never releases anything
///      that has touched the daemon session.
///   2. Agent mode starts ONLY from an explicit in-session tap on the
///      settings toggle (userToggled(on:) is the single public entry;
///      start() is private). The toggle state is NEVER persisted —
///      no UserDefaults, no @AppStorage — so a relaunch always comes
///      up OFF and no crash can lock the user out of Settings.
///   3. Teardown means exactly one thing: stopServing() on the HTTP
///      server. The daemon-session connection is left to die with
///      the process. Failure paths (watchdog, initiation error,
///      server start failure) surface the error in Settings and
///      touch nothing else.
final class AgentModeController: NSObject, ObservableObject, FBWebServerDelegate {
    /// Process-lifetime singleton. RafiPanelApp injects THIS instance;
    /// the static reference guarantees the controller — and with it
    /// every server it has ever created — outlives the process.
    static let shared = AgentModeController()

    @Published private(set) var isRunning = false
    /// True while the daemon session is being initiated (the toggle is
    /// ON but the server is not up yet).
    @Published private(set) var isStarting = false
    @Published private(set) var lastError: String?

    private var server: FBWebServer?
    private var serverThread: Thread?
    /// Servers that have stopped serving. They are RETAINED, never
    /// released: an FBWebServer that has served against the daemon
    /// session must not be deallocated while the process lives (its
    /// dealloc touches session-adjacent machinery). One small object
    /// per start/stop cycle — an acceptable, deliberate leak.
    private var retiredServers: [FBWebServer] = []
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

    /// The ONLY public entry point, called exclusively by the
    /// settings toggle's binding when the user taps it ON in this
    /// session. Nothing at launch, on appear, or from any persisted
    /// state may start agent mode (1.4.0 XPC lifetime law, point 2).
    func userToggled(on: Bool) {
        if on {
            start()
        } else {
            stop()
        }
    }

    private func start() {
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
                // Retire — do NOT release (1.4.0 XPC lifetime law,
                // point 1). The instance stays allocated for the
                // rest of the process lifetime.
                self.retiredServers.append(server)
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
        // Teardown = stop the HTTP server ONLY. The daemon-session
        // connection is never invalidated, ended, or released by us;
        // it dies with the process (1.4.0 XPC lifetime law, point 3).
        // The server instance itself is retired (retained) by the
        // server thread's completion when startServing() returns.
        server?.stopServing()
    }

    // NOTE: deliberately NO deinit teardown. This controller is a
    // process-lifetime singleton (see `shared`); nothing here may
    // stop or release session-adjacent objects on a deallocation
    // path that could race an outstanding XPC reply.

    // MARK: - FBWebServerDelegate

    func webServerDidRequestShutdown(_ webServer: FBWebServer) {
        // The server itself asked to shut down (e.g. a driver called
        // the shutdown route) — route through the controller's stop
        // path so state stays consistent and the instance is retired
        // (retained), never released.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.server === webServer else { return }
            self.stop()
        }
    }

    func webServer(_ webServer: FBWebServer, didFailToStartWithError error: Error) {
        // Without this optional delegate method FBWebServer aborts the
        // process when no port in its range can be bound.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastError = "السيرفر ما اشتغل: \(error.localizedDescription)"
            self.isRunning = false
            // Retire (retain) the failed instance and clear the
            // active reference so a later explicit tap can retry
            // with a fresh server. The daemon session is untouched.
            if self.server === webServer {
                self.retiredServers.append(webServer)
                self.server = nil
                self.serverThread = nil
            }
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
                set: { controller.userToggled(on: $0) }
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
