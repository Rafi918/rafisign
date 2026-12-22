//
//  RafiSignInstallSheet.swift
//  RafiSign 2.5.0 — Wave C: THE canonical install system
//  (share-sheet-design.md). One request type, one sheet, one shape
//  for every install entry: share (file + IPA-URL), catalog tap,
//  in-app file picker, in-app URL entry, update offers.
//
//  The sheet's stages, in the design's order — identity before
//  decisions, verdict before choice, choice before work:
//    1 «شنو هذا التطبيق»   identity (the F3 report, absorbed)
//    2 scan verdict        (B3-2, RafiSignInstallScanner)
//    3 «وين يعيش التطبيق»  hybrid type choice + quota counter
//    4 duplicate block     (absorbed into the choice stage)
//    5 «جاري التثبيت»      named staged progress
//    6 «تثبّت»             a real done state, per type
//  Every failure lands on a plain-Arabic error state inside the
//  sheet (§4 of the design) — never a raw alert, never a bundle ID
//  or folder name, and a failed signing leaves NOTHING listed
//  (the hard rule that fixes the old listed-but-unsigned bug).
//
//  Real (standalone) installs ride the standalone mechanism that
//  already exists (file bookmark + the embedded installer route,
//  as multi-LC install uses). Plumbing only: the sheet owns
//  everything before the handoff and the done state after it.
//  KNOWN LIMITATION (design §6, flagged honestly): the embedded
//  installer's own screens may surface during a real install's
//  apply step — driving its programmatic API from the host without
//  its UI is a separate investigation, not assumed here.
//

import Foundation
import SwiftUI
import UIKit

// MARK: - W5: sheet action contrast (the product palette)

/// The product palette (deep palm green + fired clay on warm
/// ivory — the same values the W7 explainer defines for its
/// cards). 2.5.0's sheet primaries were bare List buttons: the
/// system renders them as tinted TEXT, and on the device's dark
/// sheet «كمّل»/«ثبّت» came out as faint green text on dark —
/// Rafi: «اللون مال كمل خافت كلشي ما يبين». The primary action
/// of every stage is now a FILLED button (palm fill, ivory
/// text); secondary actions stay unfilled but render at full
/// primary foreground so they never drop below the same
/// legibility floor.
private enum RafiSignSheetPalette {
    static let palm = Color(red: 0.055, green: 0.302, blue: 0.180)  // #0E4D2E
    static let ivory = Color(red: 1.0, green: 0.980, blue: 0.941)   // #FFFAF0
}

private struct RafiSignSheetPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(RafiSignSheetPalette.ivory)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(RafiSignSheetPalette.palm, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

private extension View {
    /// A primary-action row: the filled button spans the row —
    /// the List's own row background/insets step aside so the
    /// fill reads as one button, not a label in a cell.
    func rafiSheetPrimaryRow() -> some View {
        self.buttonStyle(RafiSignSheetPrimaryButtonStyle())
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowBackground(Color.clear)
    }

    /// A secondary-action row: quiet (no fill) but legible —
    /// full primary foreground, never the faint tinted text.
    func rafiSheetSecondaryRow() -> some View {
        self.font(.headline)
            .foregroundStyle(.primary)
    }
}

// MARK: - Request (design §5: one request for every entry)

struct RafiSignInstallRequest {
    enum Payload {
        case file(URL)
        case remoteURL(URL)
    }

    var payload: Payload
    var context: RafiSignPendingInstall.Context
    /// Files the presenter deletes once the sheet is finished with
    /// them (the file picker's temp copy; the share inbox's staged
    /// copy of a data share — giant audit F-2). Never the user's
    /// own files.
    var cleanupURLs: [URL] = []
    /// Update offers pre-answer the duplicate block to «حدّث النسخة
    /// الموجودة» (design §5): an update is an install of a new file,
    /// but the second-copy choice is not offered for it.
    var duplicatePreanswered: Bool = false

    var origin: RafiSignInstallOrigin { context.origin }
    var isRemote: Bool {
        if case .remoteURL = payload { return true }
        return false
    }
}

// MARK: - Error states (design §4, verbatim copy)

struct RafiSignInstallErrorState: Identifiable {
    let id = UUID()
    enum Kind {
        case unreadable, notAnApp, certExpired, tunnelDown, signingFailed, downloadFailed, lowStorage, sanitizeLeak
    }
    var kind: Kind

    var title: String {
        switch kind {
        case .unreadable: return "هذا الملف ما ينقرأ"
        case .notAnApp: return "هذا مو ملف تطبيق"
        case .certExpired: return "الشهادة منتهية"
        case .tunnelDown: return "الاتصال مو جاهز"
        case .signingFailed: return "التوقيع ما كمل"
        case .downloadFailed: return "التنزيل ما كمل"
        case .lowStorage: return "ماكو مساحة كافية"
        case .sanitizeLeak: return "التنقية ما كملت"
        }
    }

    var bodyLines: [String] {
        switch kind {
        case .unreadable: return ["الملف تالف أو ناقص — التثبيت ما يكدر يكمل"]
        case .notAnApp: return ["الملف ما بيه تطبيق آيفون"]
        case .certExpired: return ["جدّد الشهادة من شاشة الإصلاح وبعدين ارجع كمّل التثبيت"]
        case .tunnelDown: return ["شغّل الـVPN وارجع", "التثبيت الحقيقي يحتاجه"]
        case .signingFailed: return ["التطبيق ما تثبّت — ما بقى منه شي بالقائمة"]
        case .downloadFailed: return ["تأكد من النت وحاول مرة ثانية"]
        case .lowStorage: return ["الجهاز يحتاج مساحة فاضية حتى يثبّت التطبيق"]
        case .sanitizeLeak: return ["التطبيق يحمل صلاحيات ما تنقبل عند أبل — التثبيت توقّف قبل ما يبدي حتى ما يفشل بنص الطريق"]
        }
    }

    var canRetry: Bool { kind == .signingFailed || kind == .downloadFailed }
    var showsRepairAction: Bool { kind == .certExpired }
    /// The tunnel error's way forward is a re-probe, not a retry:
    /// «افحص مرة ثانية» re-runs the deciding probe and, on
    /// success, continues this same session into applying.
    var showsRecheckAction: Bool { kind == .tunnelDown }
}

// MARK: - Progress lines

struct RafiSignInstallProgressLine: Identifiable {
    let id = UUID()
    var title: String
    enum State { case pending, active, done }
    var state: State = .pending
}

// MARK: - Tunnel readiness (real installs' precheck)

/// The ONE tunnel probe every surface shares (install gate,
/// renewal start/resume, pairing-card hint, self-check) — two
/// legs, mirroring the engine's proven semantics exactly:
///
/// 1. Interface leg (`isTunnelUp`, synchronous): LocalDevVPN is a
///    point-to-point tunnel — on its utun the OWN address
///    (ifa_addr) is 10.7.1.1 and 10.7.0.1 is the PEER
///    (ifa_dstaddr). Either field, on any live interface, with
///    ANY 10.7.x address counts — the engine's
///    `netinfo._is_vpn` rule. (2.5.0 read only ifa_addr and
///    demanded the `10.7.0.` prefix: the one combination this
///    addressing never produces, so every surface reported the
///    tunnel down while it was Connected.)
/// 2. Echo leg (`verifyTunnel`, the hard gates' decider): the
///    engine's UDP echo, transcribed from
///    `siboot/device/session.py` — a random word sent to 10.7.0.1
///    on a self-chosen port comes back only while LocalDevVPN's
///    PacketTunnelProvider is alive, because the provider itself
///    hands the packet back with source/destination swapped.
///    Interface OR echo → up; down only when both fail. This
///    tests the route the work will actually travel and survives
///    any future LocalDevVPN re-addressing.
///
/// Soft surfaces (pairing hint, self-check) use leg 1 alone and
/// never send traffic; leg 2 sends nothing when leg 1 already
/// proves the tunnel up.
enum RafiSignTunnelCheck {
    static func isTunnelUp() -> Bool {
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

    /// The hard gates' verdict (real-install gate, renewal
    /// start/resume): evaluated at the moment of use, never a
    /// cached verdict. The completion is delivered on the main
    /// queue (synchronously when the interface leg already proves
    /// the tunnel up). Worst case when the tunnel is genuinely
    /// down: the echo's bounded 0.6 s × 2 tries + 0.3 s gap.
    static func verifyTunnel(completion: @escaping (Bool) -> Void) {
        if isTunnelUp() {
            completion(true)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let up = udpEcho()
            DispatchQueue.main.async { completion(up) }
        }
    }

    /// session.py's `route()`: two tries with a 0.3 s gap — the
    /// first can go nowhere while LocalDevVPN comes back in the
    /// foreground.
    private static func udpEcho() -> Bool {
        for attempt in 0..<2 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
            if echoOnce() { return true }
        }
        return false
    }

    /// session.py's `udp_echo(LOOPBACK, word, 0.6)`, faithfully:
    /// bind a random ephemeral port P (49152 + rand % 16383,
    /// skipping 62078, up to 8 bind tries), connect to 10.7.0.1:P
    /// (connected, so only what comes from that endpoint is
    /// received), send a random word, and wait 0.6 s for the same
    /// word to come back. Nothing comes back without the tunnel.
    private static func echoOnce() -> Bool {
        let word = "siboot " + (0..<8).map { _ in UInt8.random(in: UInt8.min...UInt8.max) }
            .map { String(format: "%02x", $0) }.joined()
        let payload = [UInt8](word.utf8)
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var chosenPort: UInt16 = 0
        for _ in 0..<8 {
            let port = UInt16(49152 + Int.random(in: 0..<16383))
            if port == 62078 { continue }
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = port.bigEndian
            local.sin_addr = in_addr(s_addr: 0)
            let rc = withUnsafePointer(to: &local) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc == 0 { chosenPort = port; break }
        }
        guard chosenPort != 0 else { return false }

        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = chosenPort.bigEndian
        remote.sin_addr = in_addr(s_addr: inet_addr("10.7.0.1"))
        let crc = withUnsafePointer(to: &remote) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard crc == 0 else { return false }
        guard send(fd, payload, payload.count, 0) == payload.count else { return false }

        let deadline = Date().addingTimeInterval(0.6)
        var received: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return false }
            var tv = timeval(tv_sec: Int(remaining),
                             tv_usec: Int32((remaining - Double(Int(remaining))) * 1_000_000))
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { return false }
            received.append(contentsOf: buffer[0..<n])
            if String(decoding: received, as: UTF8.self).contains(word) { return true }
        }
    }
}

// MARK: - Presenter

final class RafiSignInstallPresenter: ObservableObject {
    @Published var session: RafiSignInstallSession?

    func present(_ request: RafiSignInstallRequest,
                 sharedModel: SharedModel,
                 appDelegate: LCAppModelDelegate?,
                 onOpenApp: @escaping (String) -> Void,
                 onOpenRepair: @escaping () -> Void) {
        guard session == nil else { return }
        let session = RafiSignInstallSession(request: request)
        session.sharedModel = sharedModel
        session.appDelegate = appDelegate
        session.onOpenApp = onOpenApp
        session.onOpenRepair = onOpenRepair
        session.dismissAction = { [weak self] in
            self?.session = nil
        }
        self.session = session
    }

    /// Called from the sheet's onDismiss: the session's temp work is
    /// dropped and the request's cleanup files (picker temp copies)
    /// are deleted — exactly the lifetime the old startInstallApp
    /// gave its file.
    func sheetDismissed() {
        session?.cleanupTempWork()
        if let session {
            for url in session.request.cleanupURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }
        session = nil
    }
}

// MARK: - Session (the state machine)

final class RafiSignInstallSession: ObservableObject, Identifiable {
    let id = UUID()
    let request: RafiSignInstallRequest

    enum Stage {
        case preparing, identity, verdict, choice, applying, done, error
    }

    @Published var stage: Stage = .preparing
    @Published var report: RafiSignPreInstallReport?
    @Published var scan: RafiSignScanResult?
    @Published var appIcon: UIImage?
    @Published var selectedType: RafiSignInstallType = .guest
    @Published var duplicateUpdateChosen: Bool = true
    @Published var banArmed: Bool = false
    /// W9: the verdict stage's «شيل الإعلانات» control. The
    /// strip is no longer silent-automatic: the user sees the
    /// control at the verdict stage and may decline. Default ON
    /// preserves 2.5.0's shipped behaviour (the stripped build
    /// is what gets signed); OFF installs unstripped and the
    /// install record says `strip declined`.
    @Published var stripAdsEnabled: Bool = true
    @Published var progressLines: [RafiSignInstallProgressLine] = []
    @Published var errorState: RafiSignInstallErrorState?
    @Published var signingStarted: Bool = false

    // Host wiring (set by the presenter before the sheet appears).
    // Not weak: LCAppModelDelegate is not class-bound (its conformer
    // LCAppListView is a struct) — LCAppModel holds its own delegate
    // the same strong way, and the presenter owns this session, so
    // no cycle can form through the delegate.
    weak var sharedModel: SharedModel?
    var appDelegate: LCAppModelDelegate?
    var onOpenApp: ((String) -> Void)?
    var onOpenRepair: (() -> Void)?
    var dismissAction: (() -> Void)?

    // Work state.
    private var started = false
    private var workDir: URL?
    private var stagedAppURL: URL?
    private var executableName: String?
    private var localFileURL: URL?       // the IPA on disk (payload or downloaded)
    private var accessCleanup: (() -> Void)?
    private var cancelRequested = false
    private var installedRelativePath: String?
    private var stripSucceeded: Bool? = nil

    init(request: RafiSignInstallRequest) {
        self.request = request
        if isUpdateFlow {
            // Updates are guest installs of a new file; the type is
            // not a choice and the duplicate is pre-answered.
            selectedType = .guest
            duplicateUpdateChosen = true
        }
    }

    /// An update offer (or any pre-answered duplicate) converges
    /// into the sheet as a guest update, not a fresh choice.
    var isUpdateFlow: Bool {
        request.origin == .update || request.duplicatePreanswered
    }

    // MARK: derived state for the view

    var context: RafiSignPendingInstall.Context { request.context }

    var bundleID: String { report?.bundleID ?? "" }

    var guestDuplicate: LCAppModel? {
        guard let sharedModel, !bundleID.isEmpty else { return nil }
        return (sharedModel.apps + sharedModel.hiddenApps)
            .first { $0.appInfo.bundleIdentifier() == bundleID }
    }

    var realDuplicate: Bool {
        // 2.5.3: «موجود عندك من قبل» may only be claimed for a
        // CONFIRMED install — a pending handoff is not a copy the
        // user "already has", and the install proceeds as the
        // fresh attempt it is.
        !bundleID.isEmpty && RafiSignStandaloneLedger.isConfirmed(bundleID: bundleID)
    }

    /// The duplicate block shows for the SELECTED type's home —
    /// except for updates, where it is pre-answered and locked.
    var showsDuplicateBlock: Bool {
        if isUpdateFlow { return guestDuplicate != nil }
        return selectedType == .guest ? guestDuplicate != nil : realDuplicate
    }

    var secondCopyOffered: Bool {
        !isUpdateFlow && selectedType == .guest
    }

    /// W9: the strip state as the install records state it —
    /// declined by the user, failed (installed unstripped), or
    /// nothing to say (stripped cleanly, or no strip applied).
    var stripRecordSuffix: String {
        guard let scan, scan.stripApplies else { return "" }
        if !stripAdsEnabled { return ", strip declined" }
        if stripSucceeded == false { return ", strip FAILED (installed unstripped)" }
        return ""
    }

    var quotaUsed: Int { RafiSignStandaloneLedger.usedSlots }
    var quotaRemaining: Int { RafiSignStandaloneLedger.remainingSlots }
    var quotaFull: Bool { RafiSignStandaloneLedger.isFull }

    /// 2.6.2 (device-proven defect, 2026-12-07): this IPA's
    /// bundle ID already has a standalone ledger entry — in ANY
    /// state. Apple holds exactly one copy of a bundle ID, so
    /// installing it again is an install-over of the copy that
    /// already holds the slot: it cannot consume a new slot,
    /// and the quota must never block it. (On Rafi's device the
    /// RafiPanel 1.3.2 IPA was refused as a "new" real app while
    /// RafiPanel itself was one of the three installed
    /// standalones.) This mirrors the guest panel's audited
    /// conversion rule verbatim in spirit: a fresh conversion
    /// needs a free slot; re-converting an app that already has
    /// a ledger entry needs none. The 2.5.3 confirmed-only rule
    /// still governs the «موجود عندك من قبل» CLAIM above
    /// (realDuplicate) — a pending handoff is not claimed as a
    /// copy the user has — but the quota GATE follows the slot
    /// arithmetic, not the claim: pending or confirmed, the
    /// entry's slot is the slot this install lands in.
    var realInstallOver: Bool {
        !bundleID.isEmpty && RafiSignStandaloneLedger.contains(bundleID: bundleID)
    }

    var canCancel: Bool {
        switch stage {
        case .preparing, .identity, .verdict, .choice, .error: return true
        case .applying: return !signingStarted
        case .done: return false
        }
    }

    var dismissLocked: Bool { stage == .applying && signingStarted }

    // MARK: lifecycle

    func startIfNeeded() {
        guard !started else { return }
        started = true
        Task { await prepare() }
    }

    func cancel() {
        cancelRequested = true
        cleanupTempWork()
        dismissAction?()
    }

    func cleanupTempWork() {
        accessCleanup?()
        accessCleanup = nil
        if let workDir {
            try? FileManager.default.removeItem(at: workDir)
            self.workDir = nil
        }
    }

    // MARK: Stage 0–2 — prepare, identity, verdict

    private func prepare() async {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("RafiSignInstall-\(id.uuidString)", isDirectory: true)
        workDir = work
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)

        var lines: [RafiSignInstallProgressLine] = []
        if request.isRemote {
            lines.append(.init(title: "تنزيل الملف"))
        }
        lines.append(.init(title: "فكّ ضغط الملف"))
        setProgress(lines)
        setLineState(index: 0, state: .active)

        // Resolve the payload to a local IPA file.
        let sourceURL: URL
        switch request.payload {
        case .file(let url):
            sourceURL = url
        case .remoteURL(let url):
            do {
                sourceURL = try await download(url, into: work)
            } catch {
                fail(with: isOutOfSpace(error) ? .lowStorage : .downloadFailed)
                return
            }
            setLineState(index: 0, state: .done)
            setLineState(index: 1, state: .active)
        }
        localFileURL = sourceURL

        // Security-scoped access (share-extension bookmark fallback,
        // moved here from the old installFromUrl).
        if !fm.isReadableFile(atPath: sourceURL.path) {
            accessCleanup = Self.acquireAccess(to: sourceURL)
        }

        // Decompress (the same extractor the old seam used).
        let extractDir = work.appendingPathComponent("Extract", isDirectory: true)
        try? fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let progress = Progress(totalUnitCount: 100)
        let extractResult = await Task.detached(priority: .userInitiated) {
            extract(sourceURL.path, extractDir.path, progress)
        }.value
        guard extractResult == 0 else {
            fail(with: .unreadable)
            return
        }
        let payloadDir = extractDir.appendingPathComponent("Payload")
        guard let payloadContents = try? fm.contentsOfDirectory(atPath: payloadDir.path),
              let appName = payloadContents.first(where: { $0.hasSuffix(".app") }) else {
            fail(with: .notAnApp)
            return
        }
        let stagedSource = payloadDir.appendingPathComponent(appName)
        guard LCAppInfo(bundlePath: stagedSource.path) != nil else {
            fail(with: .unreadable)
            return
        }

        // Keep a session-owned copy: the staged bundle must survive
        // for a signing retry, and the extract dir is scratch.
        let stagedCopy = work.appendingPathComponent(appName)
        do {
            try fm.copyItem(at: stagedSource, to: stagedCopy)
        } catch {
            fail(with: isOutOfSpace(error) ? .lowStorage : .unreadable)
            return
        }
        stagedAppURL = stagedCopy
        guard let finalInfo = LCAppInfo(bundlePath: stagedCopy.path) else {
            fail(with: .unreadable)
            return
        }
        if let infoPlist = NSDictionary(contentsOf: stagedCopy.appendingPathComponent("Info.plist")) as? [String: Any] {
            executableName = infoPlist["CFBundleExecutable"] as? String
        }

        // W5: «الحجم» is the IPA FILE's size — read it here, from
        // the local file this session resolved (payload file or
        // the completed download), while its access is held. The
        // report's directory-size figure becomes the separate
        // «بعد الفك» line instead of impersonating the file size.
        let ipaFileSize = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value
        let builtReport = RafiSignInstallReport.build(appInfo: finalInfo, context: context,
                                                      ipaFileSizeBytes: ipaFileSize)
        let scanResult = await Task.detached(priority: .userInitiated) {
            RafiSignInstallScanner.scan(bundleURL: stagedCopy)
        }.value

        onMain {
            self.report = builtReport
            self.scan = scanResult
            self.appIcon = finalInfo.iconIsDarkIcon(false)
            self.stage = .identity
        }
    }

    private func download(_ url: URL, into work: URL) async throws -> URL {
        let helper = DownloadHelper()
        let destination = work.appendingPathComponent(url.lastPathComponent.isEmpty ? "app.ipa" : url.lastPathComponent)
        try await helper.download(url: url, to: destination)
        if helper.cancelled {
            throw NSError(domain: "RafiSignInstall", code: 1, userInfo: [NSLocalizedDescriptionKey: "download cancelled"])
        }
        return destination
    }

    /// The share handoff's bookmark resolution, verbatim in spirit
    /// from the old installFromUrl file branch.
    private static func acquireAccess(to url: URL) -> (() -> Void)? {
        let fm = FileManager.default
        var accessed = false
        var resolved = url
        if let bookmarkData = LCUtils.appGroupUserDefault.data(forKey: "LCLaunchExtensionFileBookmark") {
            var isStale = false
            if let resolvedURL = try? URL(resolvingBookmarkData: bookmarkData,
                                          options: URL.BookmarkResolutionOptions(rawValue: 1 << 10),
                                          relativeTo: nil, bookmarkDataIsStale: &isStale) {
                resolved = resolvedURL
                accessed = resolvedURL.startAccessingSecurityScopedResource()
            }
        }
        if !fm.isReadableFile(atPath: resolved.path) && !accessed {
            accessed = resolved.startAccessingSecurityScopedResource()
        }
        guard accessed else { return nil }
        return { resolved.stopAccessingSecurityScopedResource() }
    }

    // MARK: Stage transitions

    func proceedFromIdentity() {
        stage = .verdict
    }

    func proceedFromVerdict() {
        stage = .choice
    }

    /// The «ثبّت» tap. Account-ban entries confirm twice (F9's rule,
    /// kept from the F3 card): the first tap arms, the second —
    /// with the warning in front of the user — proceeds.
    func tapInstall() {
        if report?.accountBan == true && !banArmed {
            banArmed = true
            return
        }
        if selectedType == .real {
            // Real installs stop at the choice stage when the
            // install cannot finish (design §3.5 precheck).
            if let expiry = RafiSignProfileExpiry.effectiveExpiry(apps: sharedModel?.apps ?? []),
               expiry <= Date() {
                fail(with: .certExpired)
                return
            }
            // The tunnel gate is a HARD gate, so it rests on the
            // deciding probe (interface OR live echo), evaluated
            // now, at the tap — never a cached verdict.
            RafiSignTunnelCheck.verifyTunnel { [weak self] up in
                guard let self else { return }
                if up {
                    self.beginApply()
                } else {
                    self.fail(with: .tunnelDown)
                }
            }
            return
        }
        beginApply()
    }

    /// «افحص مرة ثانية» on the tunnel error state: a real
    /// re-probe (the deciding probe again). On success the SAME
    /// session continues into applying — the prepared work is
    /// untouched, the sheet does not restart; on failure the
    /// error state simply stands.
    func recheckTunnel() {
        guard errorState?.kind == .tunnelDown else { return }
        RafiSignTunnelCheck.verifyTunnel { [weak self] up in
            guard let self, up else { return }
            self.errorState = nil
            self.beginApply()
        }
    }

    /// Past every gate: the apply step proper. Also the landing
    /// point of a passed tunnel re-probe.
    private func beginApply() {
        onMain { self.stage = .applying }
        Task {
            // The old seam's safety, kept: replacing a HIDDEN guest
            // requires unlocking first (the duplicate's existence is
            // not acted on silently).
            if selectedType == .guest, let duplicate = guestDuplicate, duplicate.uiIsHidden,
               sharedModel?.isHiddenAppUnlocked == false {
                let unlocked = (try? await LCUtils.authenticateUser()) ?? false
                if !unlocked {
                    onMain { self.stage = .choice }
                    return
                }
            }
            switch selectedType {
            case .guest: await applyGuest()
            case .real: await applyReal()
            }
        }
    }

    func retry() {
        guard let errorState else { return }
        switch errorState.kind {
        case .downloadFailed, .lowStorage:
            self.errorState = nil
            stage = .preparing
            started = true
            Task { await prepare() }
        case .signingFailed:
            self.errorState = nil
            stage = .applying
            Task { await applyGuest() }
        default:
            break
        }
    }

    func openRepair() {
        cleanupTempWork()
        dismissAction?()
        onOpenRepair?()
    }

    func openInstalledApp() {
        guard let installedRelativePath else { return }
        cleanupTempWork()
        dismissAction?()
        onOpenApp?(installedRelativePath)
    }

    func finish() {
        cleanupTempWork()
        dismissAction?()
    }

    // MARK: Stage 5 — guest apply

    private func applyGuest() async {
        guard let stagedAppURL, let sharedModel else { return }
        // Per-attempt state (a signing retry re-enters here).
        onMain { self.signingStarted = false }
        stripSucceeded = nil
        let fm = FileManager.default
        let duplicate = guestDuplicate
        let isUpdate = duplicate != nil && duplicateUpdateChosen

        var lines: [RafiSignInstallProgressLine] = []
        if request.isRemote { lines.append(.init(title: "تنزيل الملف", state: .done)) }
        lines.append(.init(title: "فكّ ضغط الملف", state: .done))
        lines.append(.init(title: "تحضير التطبيق"))
        lines.append(.init(title: "توقيع التطبيق"))
        lines.append(.init(title: "تثبيت التطبيق"))
        setProgress(lines)
        let prepIndex = lines.count - 3
        setLineState(index: prepIndex, state: .active)

        // Strip (B3-2, gated by W9's verdict-stage control):
        // the stripped build is what gets signed — unless the
        // user declined the strip, in which case the bundle is
        // signed exactly as it arrived.
        if let scan, scan.stripApplies, stripAdsEnabled {
            stripSucceeded = RafiSignInstallScanner.strip(scan, bundleURL: stagedAppURL, executableName: executableName)
        }

        // Resolve the output folder (the old seam's semantics:
        // replace reuses the existing folder; a second copy gets a
        // fresh timestamped folder; folder names never render).
        var appRelativePath = "\(bundleID.sanitizeNonACSII()).app"
        var outputFolder = LCPath.bundlePath.appendingPathComponent(appRelativePath)
        if let duplicate, isUpdate {
            appRelativePath = duplicate.appInfo.relativeBundlePath
            outputFolder = (duplicate.uiIsShared ? LCPath.lcGroupBundlePath : LCPath.bundlePath)
                .appendingPathComponent(appRelativePath)
        } else if fm.fileExists(atPath: outputFolder.path) || duplicate != nil {
            appRelativePath = "\(bundleID)_\(Int(CFAbsoluteTimeGetCurrent())).app"
            outputFolder = LCPath.bundlePath.appendingPathComponent(appRelativePath)
        }

        if cancelRequested { return }
        do {
            if isUpdate {
                try fm.removeItem(at: outputFolder)
            }
            try fm.copyItem(at: stagedAppURL, to: outputFolder)
        } catch {
            try? fm.removeItem(at: outputFolder)
            fail(with: isOutOfSpace(error) ? .lowStorage : .unreadable)
            return
        }
        if cancelRequested {
            // Cancelled while preparing: the sheet is already gone —
            // leave nothing behind.
            try? fm.removeItem(at: outputFolder)
            return
        }
        setLineState(index: prepIndex, state: .done)

        guard let finalInfo = LCAppInfo(bundlePath: outputFolder.path) else {
            try? fm.removeItem(at: outputFolder)
            fail(with: .unreadable)
            return
        }
        finalInfo.relativeBundlePath = appRelativePath
        if !isUpdate {
            RafiSignInstallReport.applyFreshInstallTemplate(to: finalInfo)
        }

        // Signing — the commit point. From here the sheet cannot be
        // cancelled («ما ينلغي هسه — التوقيع بدأ»).
        let signIndex = lines.count - 2
        setLineState(index: signIndex, state: .active)
        onMain { self.signingStarted = true }
        if duplicate?.uiDontSign ?? false || LCUtils.appGroupUserDefault.bool(forKey: "LCDontSignApp") {
            finalInfo.dontSign = true
        }
        let (signSuccess, _) = await withCheckedContinuation { (continuation: CheckedContinuation<(Bool, String?), Never>) in
            finalInfo.patchExecAndSignIfNeed(completionHandler: { success, error in
                continuation.resume(returning: (success, error))
            }, progressHandler: { _ in }, forceSign: false)
        }
        setLineState(index: signIndex, state: .done)

        guard signSuccess else {
            // THE HARD RULE: a failed signing leaves nothing listed.
            // The half-installed copy is removed and no record is
            // written — the error state says exactly that.
            try? fm.removeItem(at: outputFolder)
            RafiSignHistory.record(kind: "install", outcome: "failed",
                                   detail: "\(bundleID): signing failed, nothing listed (Wave C rule)")
            fail(with: .signingFailed)
            return
        }
        RafiSignStats.bump("installs")

        // Register (تثبيت التطبيق).
        let registerIndex = lines.count - 1
        setLineState(index: registerIndex, state: .active)
        if let duplicate, isUpdate {
            LCAppModel.copy(fromApp: duplicate, toAppInfo: finalInfo)
        } else {
            finalInfo.spoofSDKVersion = true
        }
        finalInfo.installationDate = Date.now

        var recordContext = context
        recordContext.installType = .guest
        RafiSignGuestSources.setRecord(
            RafiSignGuestSourceRecord(
                kind: recordContext.kind,
                sourceURL: recordContext.sourceURL,
                catalogEntryID: recordContext.catalogEntryID,
                installedVersion: finalInfo.version() ?? "",
                signedByProfile: RafiSignProfiles.activeID.flatMap { RafiSignProfile.read(id: $0)?.name },
                installType: RafiSignInstallType.guest.rawValue,
                scanVerdict: scan?.verdictToken),
            for: bundleID)

        // 2.5.6: retain the guest's ORIGINAL source IPA next to its
        // bundle folder (and record its name in LCAppInfo.plist),
        // so a later standalone conversion rebuilds from the
        // pristine file. The on-disk bundle cannot serve: the
        // signing step above rewrote its executable into a dylib
        // (patchExecAndSignIfNeed -> LCPatchExecSlice), which
        // installd refuses as a standalone app. Best-effort by
        // design — a failed copy never fails the install; the
        // converter then asks the user for the original IPA.
        if let localFileURL {
            let retainedName = "\(appRelativePath).source.ipa"
            let retainedURL = outputFolder.deletingLastPathComponent()
                .appendingPathComponent(retainedName)
            do {
                if fm.fileExists(atPath: retainedURL.path) {
                    try fm.removeItem(at: retainedURL)
                }
                try fm.copyItem(at: localFileURL, to: retainedURL)
                finalInfo.originalSourceIPAName = retainedName
            } catch {
                // Retention aids a future conversion only; the
                // install itself already succeeded.
            }
        }
        if let scan {
            RafiSignHistory.record(kind: "install", outcome: "ok",
                                   detail: "\(bundleID): guest install, scan=\(scan.verdictToken)\(stripRecordSuffix)")
        }

        let newModel = LCAppModel(appInfo: finalInfo, delegate: appDelegate)
        onMain {
            if let duplicate, isUpdate {
                if duplicate.uiIsHidden {
                    sharedModel.hiddenApps.removeAll { $0 == duplicate }
                    sharedModel.hiddenApps.append(newModel)
                } else {
                    sharedModel.apps.removeAll { $0 == duplicate }
                    sharedModel.apps.append(newModel)
                }
            } else {
                sharedModel.apps.append(newModel)
                if let urlSchemes = finalInfo.urlSchemes(), urlSchemes.count > 0 {
                    UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                        .addObjects(from: urlSchemes as! [Any])
                }
            }
            self.setLineState(index: registerIndex, state: .done)
            self.installedRelativePath = appRelativePath
            self.stage = .done
        }
    }

    // MARK: Stage 5 — real (standalone) apply

    private func applyReal() async {
        guard let stagedAppURL, let report else { return }
        stripSucceeded = nil
        let fm = FileManager.default

        var lines: [RafiSignInstallProgressLine] = []
        if request.isRemote { lines.append(.init(title: "تنزيل الملف", state: .done)) }
        lines.append(.init(title: "تحضير التطبيق"))
        lines.append(.init(title: "توقيع التطبيق"))
        lines.append(.init(title: "تثبيت التطبيق على الجهاز"))
        setProgress(lines)
        setLineState(index: lines.count - 3, state: .active)

        // Strip first (B3-2, gated by W9's verdict-stage
        // control): the stripped build is what gets installed —
        // unless the user declined, in which case stripSucceeded
        // stays nil and the handoff below falls back to the
        // original file (or an unstripped repackage).
        if let scan, scan.stripApplies, stripAdsEnabled {
            stripSucceeded = RafiSignInstallScanner.strip(scan, bundleURL: stagedAppURL, executableName: executableName)
        }

        // 2.5.2 standalone sanitizer gate (fix252-standalone.md
        // §3.3): if the staged bundle's entitlement set carries
        // keys a free team cannot register, rewrite it to the
        // whitelist — and then always hand off a repackaged build
        // of the sanitized bundle (the untouched-original shortcut
        // below is skipped). A clean set keeps today's behaviour
        // exactly; a sanitizer failure falls back to today's
        // handoff and is recorded (§3.4). The check + re-signing
        // run off the main actor, like the converter's packaging.
        // 2.5.5 (audit-255 B): the staged copy's PlugIns are
        // stripped first (extension points request capabilities
        // with no entitlement at all — fix 3), the sanitizer is
        // fail-closed (DER slot read, unreadable = dirty,
        // whitelist CONSTRUCTED, group/keychain values dropped),
        // and the staged bundle is verified before anything is
        // handed off (fix 4). The strip runs on the staged copy
        // only — the user's original file is never touched, and
        // stripping forces the repackaged handoff below.
        let sanitizeResult = await Task.detached(priority: .userInitiated) { () -> (suffix: String, sanitized: Bool, pluginsStripped: Bool, leaks: [String]) in
            var suffix = ""
            var pluginsStripped = false
            let plugInsURL = stagedAppURL.appendingPathComponent("PlugIns")
            if FileManager.default.fileExists(atPath: plugInsURL.path) {
                try? FileManager.default.removeItem(at: plugInsURL)
                pluginsStripped = true
                suffix += ", plugins=stripped"
            }
            var sanitized = false
            if RafiSignStandaloneSanitizer.needsSanitizing(appURL: stagedAppURL) {
                do {
                    let report = try RafiSignStandaloneSanitizer.sanitizeAppBundle(at: stagedAppURL)
                    suffix += report.historySuffix
                    sanitized = true
                } catch {
                    suffix += ", sanitize=failed-fallback"
                }
            }
            let leaks = RafiSignStandaloneSanitizer.verifyLeaks(appURL: stagedAppURL)
            return (suffix, sanitized, pluginsStripped, leaks)
        }.value

        // 2.5.5 (audit-255 B fix 4): verify what we ship — any
        // surviving non-whitelisted key refuses the handoff here
        // instead of failing at Apple's portal as error -1.
        if !sanitizeResult.leaks.isEmpty {
            RafiSignHistory.record(kind: "install", outcome: "refused",
                                   detail: "\(bundleID): standalone handoff refused — sanitize=leak(\(sanitizeResult.leaks.joined(separator: "; ")))\(sanitizeResult.suffix)")
            fail(with: .sanitizeLeak)
            return
        }

        // The handoff file: the original IPA when nothing changed,
        // otherwise a repackaged build of the staged bundle.
        let handoffURL: URL
        if stripSucceeded == nil, !sanitizeResult.sanitized, !sanitizeResult.pluginsStripped, case .file(let original) = request.payload {
            handoffURL = original
        } else {
            do {
                handoffURL = try repackageIPA(from: stagedAppURL)
            } catch {
                fail(with: isOutOfSpace(error) ? .lowStorage : .unreadable)
                return
            }
        }
        setLineState(index: lines.count - 3, state: .done)
        setLineState(index: lines.count - 2, state: .done)

        if cancelRequested { return }

        // The standalone mechanism (multi-LC's own route): file
        // bookmark in app-group defaults + the embedded installer
        // launched with the file URL. Its screens may surface from
        // here — the documented honest seam (design §6).
        do {
            let bookmark = try handoffURL.bookmarkData(
                options: URL.BookmarkCreationOptions(rawValue: 1 << 11),
                includingResourceValuesForKeys: nil,
                relativeTo: nil)
            LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionFileBookmark")
        } catch {
            fail(with: .unreadable)
            return
        }

        // The ledger entry is written at apply time as PENDING
        // (2.5.3): it is the handoff receipt, and only a later
        // reconcile() against the system turns it into the quota
        // counter's truth — a handoff whose install never lands
        // holds no slot and claims nothing.
        RafiSignStandaloneLedger.record(bundleID: bundleID, name: report.name, icon: appIcon)
        if RafiSignGuestSources.record(for: bundleID) == nil {
            RafiSignGuestSources.setRecord(
                RafiSignGuestSourceRecord(
                    kind: .manualFile,
                    installedVersion: report.version,
                    installType: RafiSignInstallType.real.rawValue,
                    scanVerdict: scan?.verdictToken),
                for: bundleID)
        }
        RafiSignHistory.record(kind: "install", outcome: "handed-off-pending",
                               detail: "\(bundleID): real (standalone) install handed off, scan=\(scan?.verdictToken ?? "none")\(stripRecordSuffix)\(sanitizeResult.suffix)")
        setLineState(index: lines.count - 1, state: .done)

        LCUtils.openSideStore(urlStr: handoffURL.absoluteString)
        onMain { self.stage = .done }
    }

    /// Repackages the staged .app into an .ipa with the same
    /// archiver the host's own archiveIPA uses (PKZipArchiver).
    private func repackageIPA(from appURL: URL) throws -> URL {
        guard let workDir else {
            throw NSError(domain: "RafiSignInstall", code: 2, userInfo: nil)
        }
        let fm = FileManager.default
        let stageDir = workDir.appendingPathComponent("Repackage", isDirectory: true)
        let payloadDir = stageDir.appendingPathComponent("Payload", isDirectory: true)
        try? fm.removeItem(at: stageDir)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        try fm.copyItem(at: appURL, to: payloadDir.appendingPathComponent(appURL.lastPathComponent))

        guard let archiverClass = NSClassFromString("PKZipArchiver") as? NSObject.Type else {
            throw NSError(domain: "RafiSignInstall", code: 3, userInfo: [NSLocalizedDescriptionKey: "archiver unavailable"])
        }
        let archiver = archiverClass.init()
        let selector = NSSelectorFromString("zippedDataForURL:")
        guard archiver.responds(to: selector),
              let data = archiver.perform(selector, with: stageDir)?.takeUnretainedValue() as? Data else {
            throw NSError(domain: "RafiSignInstall", code: 4, userInfo: [NSLocalizedDescriptionKey: "repackage failed"])
        }
        let ipaURL = workDir.appendingPathComponent("Repacked.ipa")
        try data.write(to: ipaURL, options: .atomic)
        return ipaURL
    }

    // MARK: helpers

    private func fail(with kind: RafiSignInstallErrorState.Kind) {
        onMain {
            self.errorState = RafiSignInstallErrorState(kind: kind)
            self.stage = .error
        }
    }

    private func isOutOfSpace(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError
    }

    private func setProgress(_ lines: [RafiSignInstallProgressLine]) {
        onMain { self.progressLines = lines }
    }

    private func setLineState(index: Int, state: RafiSignInstallProgressLine.State) {
        onMain {
            guard self.progressLines.indices.contains(index) else { return }
            self.progressLines[index].state = state
        }
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
}

// MARK: - The sheet view

struct RafiSignInstallSheetView: View {
    @ObservedObject var session: RafiSignInstallSession

    var body: some View {
        NavigationView {
            content
                .navigationTitle(navigationTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if session.canCancel {
                            Button("إلغاء") { session.cancel() }
                        }
                    }
                }
        }
        .task { session.startIfNeeded() }
        .interactiveDismissDisabled(session.dismissLocked)
        // RafiSign 2.5.1 (W7): the JIT card host for the sheet
        // (J2/J3 are offered from inside it). An overlay only —
        // the sheet's stages run beneath it untouched.
        .overlay {
            RafiSignJITCardOverlay()
        }
        // W7 hook J2: the first time the sheet is entered from
        // the share inbox (a shared file or a shared IPA link),
        // the share-import card is offered as the sheet appears,
        // before its stages move. One-time; later share installs
        // offer nothing.
        .onAppear {
            if session.request.origin == .sharedFile || session.request.origin == .sharedLink {
                RafiSignJITPresenter.shared.offer(.j2ShareImport)
            }
        }
    }

    private var navigationTitle: String {
        switch session.stage {
        case .preparing, .applying: return "جاري التثبيت"
        case .identity: return "شنو هذا التطبيق"
        case .verdict: return "الفحص"
        case .choice: return "وين يعيش التطبيق"
        case .done: return "تثبّت"
        case .error: return session.errorState?.title ?? ""
        }
    }

    @ViewBuilder
    private var content: some View {
        switch session.stage {
        case .preparing, .applying:
            progressView
        case .identity:
            if let report = session.report { identityView(report) }
        case .verdict:
            if let report = session.report, let scan = session.scan {
                verdictView(report: report, scan: scan)
            }
        case .choice:
            if let report = session.report { choiceView(report) }
        case .done:
            doneView
        case .error:
            if let error = session.errorState { errorView(error) }
        }
    }

    // MARK: stages 0/5 — progress

    private var progressView: some View {
        List {
            Section {
                ForEach(session.progressLines) { line in
                    HStack(spacing: 10) {
                        switch line.state {
                        case .pending:
                            Image(systemName: "circle").foregroundStyle(.secondary)
                        case .active:
                            ProgressView()
                        case .done:
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Text(line.title)
                            .foregroundStyle(line.state == .pending ? .secondary : .primary)
                    }
                }
            }
            if session.stage == .applying && session.signingStarted {
                Section {
                    Text("ما ينلغي هسه — التوقيع بدأ")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: stage 1 — identity (the F3 report, absorbed)

    private func identityView(_ report: RafiSignPreInstallReport) -> some View {
        List {
            Section {
                HStack(spacing: 12) {
                    if let icon = session.appIcon {
                        Image(uiImage: icon)
                            .resizable().scaledToFit()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.name).font(.headline)
                        // W5: «الحجم» is the IPA FILE size — the
                        // number the user knows. The extracted
                        // size, when it differs, is its own
                        // labelled line («بعد الفك»), never the
                        // headline figure (2.5.0 showed 69.5 MB
                        // extracted for a 22.9 MB file).
                        Text("الإصدار \(report.version) · الحجم \(report.sizeText)")
                            .font(.subheadline)
                        if report.showsExtractedSize {
                            Text("بعد الفك: \(report.extractedSizeText)")
                                .font(.subheadline)
                        }
                        Text("المصدر: \(report.sourceLabel)").font(.subheadline)
                    }
                }
            }
            if let warning = report.impersonationWarning {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            if report.accountBan {
                Section {
                    Label("تحذير: هذا التطبيق ممكن يعرّض حسابك للحظر", systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }
            // W3: the catalog row's untested label, repeated at the
            // identity stage — the verdict that let this install
            // proceed is "untested by us", and the sheet says so
            // before the user commits.
            if report.untestedVerdict {
                Section {
                    Label("ما جرّبناه عندنا — التثبيت على مسؤوليتك", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            // W3: a catalog install whose entry id is no longer in
            // the catalog data on this device says so here, instead
            // of proceeding anonymously.
            if report.catalogEntryMissing {
                Section {
                    Label("مدخل الكتالوج لهذا التطبيق ما لكيناه بنسخة الكتالوج الحالية على جهازك", systemImage: "questionmark.circle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section(header: Text("شنو يطلب التطبيق")) {
                if report.capabilities.isEmpty {
                    Text("ما معلن عن صلاحيات خاصة")
                } else {
                    ForEach(report.capabilities, id: \.self) { capability in
                        Text(capability)
                    }
                }
                if report.hasTweakDylibs {
                    Label("بيه ملفات تعديل (dylib) داخل الحزمة", systemImage: "wrench.and.screwdriver")
                }
            }
            Section {
                Text("هذا التقرير يقرأ اللي مكتوب بالملف بس — مو حكم على التطبيق")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("كمّل") { session.proceedFromIdentity() }
                    .rafiSheetPrimaryRow()
            }
        }
    }

    // MARK: stage 2 — the verdict

    private func verdictView(report: RafiSignPreInstallReport, scan: RafiSignScanResult) -> some View {
        // W9: findings split by what can be done about them.
        // Strippable promo dylibs (the scanner's strippable set,
        // matched back to their finding lines by file name) sit
        // under the «شيل الإعلانات» control; a mod's own
        // libraries are integral — labelled, never offered for
        // stripping. A dangerous verdict keeps 2.5.0's flat
        // rendering: the install is blocked, so no control is
        // offered at all.
        let grouped = scan.state != .dangerous
        let strippableNames = Set(scan.strippableDylibFiles.map(\.lastPathComponent))
        let findingPrefix = "ملف تعديل مضاف: "
        var strippableLines: [String] = []
        var integralLines: [String] = []
        for line in scan.findingLines {
            if line.hasPrefix(findingPrefix),
               strippableNames.contains(String(line.dropFirst(findingPrefix.count))) {
                strippableLines.append(line)
            } else if line != "إعلانات مضافة من المصدر" {
                integralLines.append(line)
            }
        }
        return List {
            Section {
                switch scan.state {
                case .clean:
                    Label("الفحص: نظيف", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.green).font(.headline)
                    Text("ما لقينا إضافات غريبة داخل الملف")
                        .font(.subheadline)
                case .additions:
                    Label("الفحص: بيه إضافات", systemImage: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange).font(.headline)
                case .dangerous:
                    Label("الفحص: خطر — التثبيت موقوف", systemImage: "xmark.shield.fill")
                        .foregroundStyle(.red).font(.headline)
                }
                if !grouped {
                    ForEach(scan.findingLines, id: \.self) { line in
                        Text(line).font(.subheadline)
                    }
                }
                if let reason = scan.dangerousReason {
                    Text(reason).font(.subheadline).foregroundStyle(.red)
                }
            }
            if grouped, scan.stripApplies {
                // The ads finding + its control (W9): ON by
                // default — 2.5.0's automatic strip, now visible
                // and declinable.
                Section {
                    if scan.promoFound {
                        Text("إعلانات مضافة من المصدر").font(.subheadline)
                    }
                    ForEach(strippableLines, id: \.self) { line in
                        Text(line).font(.subheadline)
                    }
                    Toggle("شيل الإعلانات", isOn: $session.stripAdsEnabled)
                        .font(.subheadline.weight(.semibold))
                    Text(session.stripAdsEnabled
                         ? "الإضافات الترويجية تنشال قبل التثبيت — النسخة اللي تنثبّت هي النظيفة"
                         : "راح تنثبّت النسخة مثل ما هي — ويا إعلاناتها")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if grouped, scan.promoFound {
                // Promo markers found but the strippable set is
                // empty — nothing separates from the app safely.
                // The stage says exactly that; no control.
                Section {
                    Text("إعلانات مضافة من المصدر").font(.subheadline)
                    Text("ماكو ملف إعلانات ينفصل عن التطبيق وينشال بأمان — فتبقى مثل ما هي")
                        .font(.subheadline)
                }
            }
            if grouped, !integralLines.isEmpty {
                Section {
                    ForEach(integralLines, id: \.self) { line in
                        Text(line).font(.subheadline)
                    }
                    Text("جزء من التعديل نفسه — شيلها يخرب التطبيق")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Text("هذا الفحص يقرأ اللي داخل الملف — مو حكم على التطبيق")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                if scan.state == .dangerous {
                    // Cancel here is the stage's way forward,
                    // kept quiet but at full legibility (W5).
                    Button("إلغاء") { session.cancel() }
                        .rafiSheetSecondaryRow()
                } else {
                    Button("كمّل") { session.proceedFromVerdict() }
                        .rafiSheetPrimaryRow()
                }
            }
        }
    }

    // MARK: stages 3+4 — the choice (and the duplicate block)

    private func choiceView(_ report: RafiSignPreInstallReport) -> some View {
        List {
            Section {
                Text("التطبيقات الحقيقية: مستعمل \(session.quotaUsed) من 3 — باقي \(session.quotaRemaining)")
                    .font(.subheadline.weight(.semibold))
            }

            if !session.isUpdateFlow {
                Section {
                    typeRow(
                        type: .real,
                        title: "تطبيق حقيقي",
                        lines: session.realInstallOver
                            ? ["ينزل على شاشتك الرئيسية باسمه وصورته الأصلية",
                               "مثبّت عندك من قبل — التثبيت يحدّثه فوق النسخة الحالية وما ياخذ خانة جديدة",
                               "ينثبّت بدون إضافات التطبيق (الودجت والمشاركة وسيري)"]
                            : ["ينزل على شاشتك الرئيسية باسمه وصورته الأصلية",
                               "ياخذ خانة وحدة من حصّة أبل",
                               "ينثبّت بدون إضافات التطبيق (الودجت والمشاركة وسيري)"],
                        // 2.6.2: the quota blocks only a genuinely
                        // NEW standalone. An install-over of a
                        // ledger entry lands in the slot that
                        // entry already holds (realInstallOver).
                        disabled: session.quotaFull && !session.realInstallOver,
                        disabledNote: session.quotaFull && !session.realInstallOver
                            ? "الحصّة مليانة — احذف تطبيق حقيقي أول، أو اختار داخل رافي ساين"
                            : nil)
                    typeRow(
                        type: .guest,
                        title: "داخل رافي ساين",
                        lines: ["يشتغل من قائمة تطبيقاتي — ما ياخذ خانة من الحصّة",
                                "ينفتح من داخل رافي ساين"],
                        disabled: false,
                        disabledNote: nil)
                }
            }

            if session.showsDuplicateBlock {
                Section {
                    Text("هذا التطبيق موجود عندك من قبل")
                        .font(.subheadline.weight(.semibold))
                    if session.secondCopyOffered {
                        duplicateRow(update: true, title: "حدّث النسخة الموجودة",
                                     subtitle: "يبدّل التطبيق — وبياناتك تبقى مثل ما هي")
                        duplicateRow(update: false, title: "ثبّته نسخة ثانية بصفها",
                                     subtitle: nil)
                    } else {
                        Label("حدّث النسخة الموجودة", systemImage: "checkmark.circle.fill")
                        Text("يبدّل التطبيق — وبياناتك تبقى مثل ما هي")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            if report.accountBan {
                Section {
                    Label("تحذير: هذا التطبيق ممكن يعرّض حسابك للحظر", systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                    if session.banArmed {
                        Text("اضغط «ثبّت» مرة ثانية حتى تكمل — التأكيد الثاني")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Button(session.banArmed ? "ثبّت — تأكيد" : "ثبّت") { session.tapInstall() }
                    .rafiSheetPrimaryRow()
            }
        }
    }

    private func typeRow(type: RafiSignInstallType, title: String, lines: [String],
                         disabled: Bool, disabledNote: String?) -> some View {
        Button {
            if !disabled {
                // RafiSign 2.5.1 (W7) hook J3: the FIRST tap of
                // the real-app row offers its card and does NOT
                // complete the selection — dismissing the card
                // returns the user to an un-chosen choice, and he
                // taps the row again to confirm (design §4.1).
                // Once the card is seen (or the offer is dropped
                // because another card is up), the tap selects
                // exactly as before.
                if type == .real, session.selectedType != .real,
                   RafiSignJITPresenter.shared.offer(.j3RealChoice) {
                    return
                }
                session.selectedType = type
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: session.selectedType == type && !disabled
                      ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(disabled ? .secondary : .primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    ForEach(lines, id: \.self) { line in
                        Text(line).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let disabledNote {
                        Text(disabledNote).font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
        }
        .disabled(disabled)
        .foregroundStyle(.primary)
    }

    private func duplicateRow(update: Bool, title: String, subtitle: String?) -> some View {
        Button {
            session.duplicateUpdateChosen = update
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: session.duplicateUpdateChosen == update
                      ? "checkmark.circle.fill" : "circle")
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .foregroundStyle(.primary)
    }

    // MARK: stage 6 — done

    private var doneView: some View {
        List {
            Section {
                Label("تثبّت بنجاح", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.headline)
                if session.selectedType == .guest {
                    Text("صار موجود بقائمة تطبيقاتي")
                } else {
                    Text("صار على شاشتك الرئيسية باسمه وصورته الأصلية")
                    Text("شهادته تتجدد ويا باقي التطبيقات")
                }
            }
            Section {
                if session.selectedType == .guest {
                    Button("افتح التطبيق") { session.openInstalledApp() }
                        .rafiSheetPrimaryRow()
                    Button("تم") { session.finish() }
                        .rafiSheetSecondaryRow()
                } else {
                    Button("تم") { session.finish() }
                        .rafiSheetPrimaryRow()
                }
            }
        }
    }

    // MARK: error states

    private func errorView(_ error: RafiSignInstallErrorState) -> some View {
        List {
            Section {
                Label(error.title, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.headline)
                ForEach(error.bodyLines, id: \.self) { line in
                    Text(line).font(.subheadline)
                }
            }
            Section {
                if error.showsRepairAction {
                    Button("روح لشاشة الإصلاح") { session.openRepair() }
                        .rafiSheetPrimaryRow()
                }
                if error.showsRecheckAction {
                    Button("افحص مرة ثانية") { session.recheckTunnel() }
                        .rafiSheetPrimaryRow()
                }
                if error.canRetry {
                    Button("حاول مرة ثانية") { session.retry() }
                        .rafiSheetPrimaryRow()
                }
                Button("إلغاء") { session.cancel() }
                    .rafiSheetSecondaryRow()
            }
        }
    }
}
