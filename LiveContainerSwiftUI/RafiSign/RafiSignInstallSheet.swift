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
        case unreadable, notAnApp, certExpired, tunnelDown, signingFailed, downloadFailed, lowStorage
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
        }
    }

    var canRetry: Bool { kind == .signingFailed || kind == .downloadFailed }
    var showsRepairAction: Bool { kind == .certExpired }
}

// MARK: - Progress lines

struct RafiSignInstallProgressLine: Identifiable {
    let id = UUID()
    var title: String
    enum State { case pending, active, done }
    var state: State = .pending
}

// MARK: - Tunnel readiness (real installs' precheck)

/// LocalDevVPN's tunnel lives in the 10.7.0.0/24 neighbourhood
/// (the same endpoint RafiBoot's route check probes). Presence of
/// a 10.7.0.x address on a live interface is the in-app signal
/// that the tunnel is up — no traffic is sent for the check.
enum RafiSignTunnelCheck {
    static func isTunnelUp() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&head) == 0, let first = head else { return false }
        defer { freeifaddrs(first) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = current {
            defer { current = iface.pointee.ifa_next }
            guard iface.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let addr = iface.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            if String(cString: host).hasPrefix("10.7.0.") { return true }
        }
        return false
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
        !bundleID.isEmpty && RafiSignStandaloneLedger.contains(bundleID: bundleID)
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

    var quotaUsed: Int { RafiSignStandaloneLedger.usedSlots }
    var quotaRemaining: Int { RafiSignStandaloneLedger.remainingSlots }
    var quotaFull: Bool { RafiSignStandaloneLedger.isFull }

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

        let builtReport = RafiSignInstallReport.build(appInfo: finalInfo, context: context)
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
            if !RafiSignTunnelCheck.isTunnelUp() {
                fail(with: .tunnelDown)
                return
            }
        }
        stage = .applying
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

        // Strip (B3-2): the stripped build is what gets signed.
        if let scan, scan.stripApplies {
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
        if let scan {
            RafiSignHistory.record(kind: "install", outcome: "ok",
                                   detail: "\(bundleID): guest install, scan=\(scan.verdictToken)\(stripSucceeded == false ? ", strip FAILED (installed unstripped)" : "")")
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

        // Strip first: the stripped build is what gets installed.
        if let scan, scan.stripApplies {
            stripSucceeded = RafiSignInstallScanner.strip(scan, bundleURL: stagedAppURL, executableName: executableName)
        }

        // The handoff file: the original IPA when nothing changed,
        // otherwise a repackaged build of the staged bundle.
        let handoffURL: URL
        if stripSucceeded == nil, case .file(let original) = request.payload {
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

        // The ledger is written at apply time (design §6) — it is
        // the quota counter's source of truth.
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
        RafiSignHistory.record(kind: "install", outcome: "ok",
                               detail: "\(bundleID): real (standalone) install handed off, scan=\(scan?.verdictToken ?? "none")")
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
                        Text("الإصدار \(report.version) · الحجم \(report.sizeText)")
                            .font(.subheadline)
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
                    .font(.headline)
            }
        }
    }

    // MARK: stage 2 — the verdict

    private func verdictView(report: RafiSignPreInstallReport, scan: RafiSignScanResult) -> some View {
        List {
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
                ForEach(scan.findingLines, id: \.self) { line in
                    Text(line).font(.subheadline)
                }
                if let reason = scan.dangerousReason {
                    Text(reason).font(.subheadline).foregroundStyle(.red)
                }
                if scan.stripApplies {
                    Text("الإضافات الترويجية تنشال قبل التثبيت — النسخة اللي تنثبّت هي النظيفة")
                        .font(.subheadline)
                }
            }
            Section {
                Text("هذا الفحص يقرأ اللي داخل الملف — مو حكم على التطبيق")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                if scan.state == .dangerous {
                    Button("إلغاء") { session.cancel() }
                        .font(.headline)
                } else {
                    Button("كمّل") { session.proceedFromVerdict() }
                        .font(.headline)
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
                        lines: ["ينزل على شاشتك الرئيسية باسمه وصورته الأصلية",
                                "ياخذ خانة وحدة من حصّة أبل"],
                        disabled: session.quotaFull,
                        disabledNote: session.quotaFull ? "الحصّة مليانة — احذف تطبيق حقيقي أول، أو اختار داخل رافي ساين" : nil)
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
                    .font(.headline)
            }
        }
    }

    private func typeRow(type: RafiSignInstallType, title: String, lines: [String],
                         disabled: Bool, disabledNote: String?) -> some View {
        Button {
            if !disabled { session.selectedType = type }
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
                        .font(.headline)
                }
                Button("تم") { session.finish() }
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
                        .font(.headline)
                }
                if error.canRetry {
                    Button("حاول مرة ثانية") { session.retry() }
                        .font(.headline)
                }
                Button("إلغاء") { session.cancel() }
            }
        }
    }
}
