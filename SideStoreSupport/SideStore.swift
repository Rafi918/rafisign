//
//  SideStore.swift
//  SideStoreSupport
//
//  Created by s s on 2025/7/20.
//

import Foundation
import AppIntents
import UserNotifications

@available(iOS 17.0, *)
func performIntentRefresh(identifier: String, mangledTypeName: String, intentProgress: Progress) async throws {
    intentProgress.totalUnitCount = 100
    if UserDefaults.isSideStore() {
        try await SideStoreIntentCaller.shared.callRefreshIntent(mangledTypeName: mangledTypeName)
    } else {
        // 2.6.2 (device-proven defect, 2026-12-07): the host
        // branch no longer launches the LiveProcess guest to run
        // SideStore's RefreshAllAppsIntent in-process — that path
        // renewed only the host app (the intent's 27-second
        // deadline + foreground-continuation cannot complete in
        // a LiveProcess guest, and the concurrent refresh
        // pipelines die with the executor when the host's own
        // install lands; the full analysis lives in the app
        // target's RafiSignGuestRefresh.swift). The renewal now
        // executes as SideStore's own manual full-refresh inside
        // the fully launched guest. This intent runs in the host
        // process, so all it does here is plant the request flag
        // in the host's own defaults: the host consumes it at
        // the next foreground/launch (snapshot the ledger, plant
        // the guest one-shot, open the guest) and the verdict
        // rides the pending-verification marker the prelude
        // planted, exactly as before. RefreshHandler and the
        // LiveProcess XPC machinery remain for the guest's
        // notification forwarding; they are no longer a refresh
        // path.
        // 2.6.3: RefreshAllAppsWidgetIntent calls this function
        // WITHOUT the RefreshAllAppsIntent prelude, so on that
        // path no pending-verification marker was ever planted and
        // the renewal it triggers would go unjudged (no per-app
        // refresh-app verdicts, no verified stamp). Plant the
        // marker here — the one seam both intents pass through —
        // so every host-side intent refresh converges on the same
        // verdict recording. plantPendingVerificationMarker is a
        // no-op when a marker already stands, so the shortcut
        // path (whose prelude planted it with the same shape,
        // source "shortcut", budgeted false) is unchanged.
        RafiSignIntentPrelude.plantPendingVerificationMarker()
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: "RafiSignShortcutRefreshRequestedAt")
        intentProgress.completedUnitCount = 100
    }
}

@available(iOS 17.0, *)
public struct RefreshAllAppsWidgetIntent: AppIntent, ProgressReportingIntent
{
    public static var title: LocalizedStringResource { "Refresh Apps via Widget" }
    public static var isDiscoverable: Bool { false } // Don't show in Shortcuts or Spotlight.
    
    public init() {}
    
    public func perform() async throws -> some IntentResult
    {
        try await performIntentRefresh(identifier: "RefreshAllAppsWidgetIntent", mangledTypeName: "9SideStore26RefreshAllAppsWidgetIntentV", intentProgress: progress)
        return .result()
    }
}

@available(iOS 17.0, *)
public struct RefreshAllAppsIntent: AppIntent, CustomIntentMigratedAppIntent, PredictableIntent, ProgressReportingIntent, ForegroundContinuableIntent
{
    public static let intentClassName = "RefreshAllIntent"
    
    public static var title: LocalizedStringResource = "Refresh All Apps"
    public static var description = IntentDescription("Requests a refresh. Open RafiSign with LocalDevVPN within 15 minutes to start it.")
    
    public init() {}
    
    public static var parameterSummary: some ParameterSummary {
        Summary("Refresh All Apps")
    }
    
    public static var predictionConfiguration: some IntentPredictionConfiguration {
        IntentPrediction {
            DisplayRepresentation(
                title: "Refresh All Apps",
                subtitle: ""
            )
        }
    }
    
    public func perform() async throws -> some IntentResult & ProvidesDialog
    {
        // 2.5.8 (audit-258 F2): the headless prelude. This struct is
        // the HOST-side registration (the guest runs its own intent
        // type in-process, resolved by mangled name), so perform()
        // runs in the host process — where the RafiSign layer's
        // stores live. Before 2.5.8 a Shortcuts call bypassed that
        // layer entirely: no tunnel handling (a raw guest failure
        // when the VPN was off) and no verification marker (the
        // outcome was never judged). The prelude restores both,
        // within what this target can reach: the funnel itself
        // lives in the app target and cannot be depended on from
        // here, so the marker is the bridge — the next host launch
        // verifies the outcome exactly as it does for in-app
        // attempts (2.5.7). The isSideStore guard is insurance: in
        // the guest process none of this may run (different store).
        // 2.6.0 (Zeus take ⑤): a failed AUTOMATED refresh must not
        // be silent. The automation runs unattended (charger /
        // night), and before 2.6.0 a failure surfaced nowhere until
        // the user happened to open the app. On any error from the
        // prelude or the refresh, the host posts a local
        // notification saying so — then rethrows, so Shortcuts
        // still sees the failure exactly as before. There is NO
        // success notification: a clean intent run is not a
        // verified renewal (the verdict belongs to the next
        // launch, 2.5.7), and this process must not claim one.
        do {
            if !UserDefaults.isSideStore() {
                try await RafiSignIntentPrelude.waitForTunnelOrThrow()
                RafiSignIntentPrelude.plantPendingVerificationMarker()
            }
            try await performIntentRefresh(identifier: "RefreshAllIntent", mangledTypeName: "9SideStore20RefreshAllAppsIntentV", intentProgress: progress)
            if !UserDefaults.isSideStore() {
                // 2.6.2: the refresh itself now runs inside the
                // SideStore guest (see performIntentRefresh's new
                // host branch). Bring the host forward so it can
                // consume the planted request immediately — open
                // the guest and hand the renewal over. Best
                // effort by design: a context that cannot
                // foreground (or a user who declines) leaves the
                // flag standing for the next host activation, and
                // must never surface as a refresh failure — nothing
                // has failed, and the failure notification below is
                // reserved for the prelude/refresh errors it has
                // always meant.
                try? await requestToContinueInForeground()
            }
        } catch {
            if !UserDefaults.isSideStore() {
                RafiSignIntentPrelude.notifyRefreshFailed(error: error)
            }
            throw error
        }
        // The old dialog claimed "All apps have been refreshed." —
        // a verification this process cannot have (the host term
        // is judged at the next launch). Say what is true.
        let message: IntentDialog
        if UserDefaults.isSideStore() {
            message = RafiSignIntentPrelude.arabic
                ? "خلص طلب SideStore. تأكد من تواريخ الصلاحية."
                : "SideStore finished the request. Check the expiration dates."
        } else {
            message = RafiSignIntentPrelude.arabic
                ? "انطلب التجديد. افتح رافي ساين والـ VPN شغّال خلال ١٥ دقيقة حتى يبدأ، وتأكد من تواريخ الصلاحية."
                : "Refresh requested. Open RafiSign with LocalDevVPN within 15 minutes to start it, then check expiration dates."
        }
        return .result(dialog: message)
    }

}

/// 2.5.8 (audit-258 F2/P1): the first-class App Shortcut for the
/// renewal intent, so a مستخدم finds «تجديد التطبيقات» ready-made
/// in Shortcuts (and can bind it to an automation) instead of
/// hunting for the raw action. Arabic phrases first — the audience
/// is Arabic; the English phrase rides along for mixed-locale
/// devices.
@available(iOS 17.0, *)
public struct RafiSignAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllAppsIntent(),
            phrases: [
                "جدّد تطبيقات \(.applicationName)",
                "جدّد الشهادة في \(.applicationName)",
                "Refresh apps with \(.applicationName)"
            ],
            shortTitle: "تجديد التطبيقات",
            systemImageName: "arrow.clockwise"
        )
    }
}

/// 2.5.8 (audit-258 F2): the intent's headless prelude — tunnel
/// wait + the pending-verification marker, implemented locally in
/// this target (the app target's RafiSignTunnelCheck /
/// RafiSignProfileExpiry cannot be imported from here; the
/// semantics are mirrored exactly and the duplication is deliberate
/// and bounded to these two small readers).
@available(iOS 17.0, *)
enum RafiSignIntentPrelude {
    static var arabic: Bool {
        Locale.preferredLanguages.first?.hasPrefix("ar") == true
    }


    /// The tunnel scan, mirroring RafiSignTunnelCheck.isTunnelUp
    /// (audit-258 §3): an interface is the LocalDevVPN tunnel when
    /// its OWN address OR its peer address (ifa_dstaddr — the
    /// 2026-12-03 root cause: the utun's own address is 10.7.1.1,
    /// 10.7.0.1 is the peer) starts with 10.7. on an up interface.
    static func tunnelIsUp() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&head) == 0, let first = head else { return false }
        defer { freeifaddrs(first) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = current {
            defer { current = iface.pointee.ifa_next }
            guard iface.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            // A Wi-Fi network using 10.7.x.x is not a point-to-point VPN.
            guard iface.pointee.ifa_flags & UInt32(IFF_POINTOPOINT) != 0 else { continue }
            if numericAddress(iface.pointee.ifa_addr).hasPrefix("10.7.") { return true }
            if numericAddress(iface.pointee.ifa_dstaddr).hasPrefix("10.7.") { return true }
        }
        return false
    }

    private static func numericAddress(_ addr: UnsafeMutablePointer<sockaddr>?) -> String {
        guard let addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { return "" }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return String(cString: host)
    }

    /// A Shortcuts automation connects the VPN and calls this
    /// intent immediately after (the Set VPN action returns when
    /// the connection STARTS, not when the tunnel is usable), so
    /// the intent waits briefly for the tunnel instead of failing
    /// on the spot: one scan per second, ten seconds at most. Still
    /// down → an honest Arabic error Shortcuts can show, never a
    /// raw guest failure and never a sign-in attempt (the refresh
    /// machinery's saved session is the only credential path, and
    /// nothing here touches it).
    static func waitForTunnelOrThrow() async throws {
        for _ in 0..<10 {
            if tunnelIsUp() { return }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        if tunnelIsUp() { return }
        throw NSError(domain: "RafiSign", code: 3, userInfo: [NSLocalizedDescriptionKey: arabic ? "ما لكيت اتصال LocalDevVPN. شغّله وجرّب الاختصار من جديد." : "LocalDevVPN was not detected. Connect and retry the shortcut."])
    }

    /// 2.6.0 (Zeus take ⑤): the failure notification for the
    /// unattended path. Posted from the intent, under the host
    /// app's own identity (this target already posts the guest's
    /// notification requests through RefreshHandler.add). The
    /// tunnel case gets its own body — it is the one failure the
    /// user can fix in ten seconds, and it is the analog of the
    /// "no connection" notification other signers surface. Every
    /// other failure gets the honest generic line: the class-level
    /// reasons live in the app target's classifier, which this
    /// target cannot reach, and inventing a reason here would be
    /// worse than pointing at the repair screen. One post per
    /// failed attempt — the intent IS one attempt.
    static func notifyRefreshFailed(error: Error) {
        let nsError = error as NSError
        let tunnelDown = nsError.domain == "RafiSign" && nsError.code == 3
        let content = UNMutableNotificationContent()
        content.title = "RafiSign"
        content.body = tunnelDown
            ? "التجديد التلقائي ما اشتغل — الـ VPN مطفي. شغّل LocalDevVPN وخلّي الاختصار يشتغل مرة ثانية"
            : "التجديد التلقائي ما انجح — افتح رافي ساين وشوف شاشة الإصلاح"
        if !arabic {
            content.body = tunnelDown
                ? "LocalDevVPN was not detected. Connect and retry the shortcut."
                : "Refresh failed. Open RafiSign to check the repair screen."
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: "rafisign.refresh.failed", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// Plants the SAME marker dictionary the app target's
    /// attemptRefresh plants (key + shape are the contract;
    /// consumePendingVerification in RafiSignHealth reads it at the
    /// next launch). hostBefore is parsed from the host's embedded
    /// profile — the one term the launch verdict judges by
    /// (audit-257) and the only one readable from this target; the
    /// guest/effective terms ride as 0 (= absent), which the
    /// consumer already handles. budgeted = false: an automation
    /// the user built is a human-initiated refresh, recorded under
    /// the manual kind, never against the watchdog budget.
    static func plantPendingVerificationMarker() {
        // 2.5.9 (audit-258 second pass): plant only when no marker
        // is standing. The marker is a single slot; an in-app
        // attempt that is already in flight planted it with ITS
        // baselines and budgeted flavor, and overwriting it here
        // would have that attempt's outcome judged — and accounted
        // — as this shortcut's (or vice versa lose this one's
        // flavor). A standing marker means a refresh verdict is
        // already pending on the same shared machinery; this
        // shortcut's refresh runs regardless and its effect on the
        // profiles is exactly what the standing marker's launch
        // verdict measures. (attemptRefresh keeps its audited
        // supersede: its baselines are read fresh at its start.)
        guard UserDefaults.standard.dictionary(forKey: "RafiSignPendingRefreshVerification") == nil else { return }
        var hostBefore: TimeInterval = 0
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let start = data.range(of: Data("<?xml".utf8)),
           let end = data.range(of: Data("</plist>".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
           let expiry = plist["ExpirationDate"] as? Date {
            hostBefore = expiry.timeIntervalSince1970
        }
        let marker: [String: Any] = [
            "hostBefore": hostBefore,
            "guestBefore": 0.0,
            "effectiveBefore": 0.0,
            "at": Date().timeIntervalSince1970,
            "source": "shortcut",
            "budgeted": false,
        ]
        UserDefaults.standard.set(marker, forKey: "RafiSignPendingRefreshVerification")
    }
}


class RefreshHandler: NSObject, RefreshServer {
    var c: UnsafeContinuation<(), any Error>? = nil
    var launchContinuation: UnsafeContinuation<(), any Error>? = nil
    var progress: Progress? = nil
    var listener: NSXPCListener? = nil
    var sideStorePid: Int32 = 0
    var client: RefreshClient? = nil
    var ext: NSExtension? = nil
    
    static var shared = RefreshHandler()
    
    func startRefresh(identifier: String, mangledName: String) async throws {
        if sideStorePid <= 0 || getpgid(sideStorePid) <= 0, let c {
            c.resume(throwing: NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Built-in SideStore quit unexpectedly"]))
            self.c = nil
        }
        
        if c != nil {
            throw NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Another refresh task is in progress."])
        }
        
        if listener == nil {
            guard let listener = startAnonymousListener(self) else {
                return
            }
            self.listener = listener
        }
        guard let listener = self.listener else {
            return
        }

        // launch SideStore if it's not running
        if (sideStorePid <= 0 || getpgid(sideStorePid) <= 0) && launchContinuation == nil {
            let lcHome = String(cString:getenv("LC_HOME_PATH"))
            let sideStoreHomeURL = URL(fileURLWithPath: lcHome).appendingPathComponent("Documents/SideStore")
            let bookmarkData = bookmarkForURL(sideStoreHomeURL)!

            // start LiveProcess
            let extensionItem = NSExtensionItem()
            extensionItem.userInfo = [
                "selected": "builtinSideStore",
                "bookmarks": [bookmarkData],
                "endpoint": listener.endpoint
            ]

            guard let liveProcessURL = UserDefaults.lcMainBundle().builtInPlugInsURL?.appendingPathComponent("LiveProcess.appex"),
                  let liveProcessBundle = Bundle(url: liveProcessURL)
            else {
                NSLog("Unable to locate LiveProcess bundle")
                throw NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to locate LiveProcess bundle. To use the Refresh All Apps shortcut, reinstall LiveContainer+SideStore with LiveProcess installed. If you use SideStore, choose \"Keep App Extensions (Use Main Profile)\". If you use PlumeImpactor, choose \"Only Register Main Bundle\". For other sideloaders, select keep all extensions, i.e. DO NOT Remove any extension."])
            }
            
            var ext : NSExtension?
            do {
                ext = try NSExtension(identifier: liveProcessBundle.bundleIdentifier)
            } catch {
                NSLog("Failed to start extension \(error)")
                throw NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to start extension \(error). To use the Refresh All Apps shortcut, reinstall LiveContainer+SideStore with LiveProcess installed. If you use SideStore, choose \"Keep App Extensions (Use Main Profile)\". If you use Impactor, choose \"Only Register Main Bundle\". For other sideloaders, select keep all extensions, i.e. DO NOT Remove any extension."])
            }
            guard let ext else {
                return
            }
            self.ext = ext
            
            ext.setRequestInterruptionBlock { uuid in
                self.c?.resume(throwing: NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Built-in SideStore quit unexpectedly"]))
                self.c = nil
                self.sideStorePid = 0
                self.launchContinuation = nil
            }
            
            let uuid = await ext.beginRequest(withInputItems: [extensionItem])
            sideStorePid = ext.pid(forRequestIdentifier: uuid)
            
            try await withUnsafeThrowingContinuation { c in
                self.launchContinuation = c
                DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
                    if let c = self.launchContinuation {
                        c.resume(throwing: NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Built-in SideStore failed to start in reasonable time"]))
                        self.launchContinuation = nil
                        ext._kill(9)
                    }
                }
            }
        }
        self.client?.refreshAllApps(withIdentifier: identifier, mangledTypeName: mangledName)
        
        try await withUnsafeThrowingContinuation { c in
            self.c = c
        }
        
    }
    
    func updateProgress(_ value: Double) {
        progress?.completedUnitCount = Int64(value*100)
    }
    
    func finish(_ error: String?) {
        if let error {
            c?.resume(throwing: NSError(domain: "SideStore", code: 1, userInfo: [NSLocalizedDescriptionKey: error]))
            c = nil
        } else {
            c?.resume()
            c = nil
        }
    }
    
    func onConnection(_ connection: NSXPCConnection!) {
        connection.remoteObjectInterface = NSXPCInterface(with: RefreshClient.self)
        client = connection.remoteObjectProxy as? RefreshClient
    }
    
    func finishedLaunching() {
        launchContinuation?.resume()
        launchContinuation = nil
    }

    func add(_ request: UNNotificationRequest) {
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("Failed to add SideStore notification: \(error)")
            }
        }
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    
}
