//
//  RafiSignGuestPanel.swift
//  RafiSign batch 1 — the RafiSign section of a guest's page:
//  F6b Safe Launch, F7 visual hiding, V2-2 clones, V2-8 compatibility
//  preset, §2.8.3 per-guest multitask preference, F5 snapshot entry,
//  F2 source state, F4 signed-by label, and the §1.7 «Erosion» card.
//
//  Mode discipline (F6/P-7): remedy-class controls (compat preset,
//  multitask preference beyond the default) are Developer-Mode only;
//  Friends Mode sees state, not switches. Nothing here touches
//  upstream's isHidden/isLocked/authenticateUser (F7 rule).
//

import SwiftUI

struct RafiSignGuestPanel: View {
    @ObservedObject var model: LCAppModel
    @EnvironmentObject var sharedModel: SharedModel
    @State private var refreshToken = 0
    @State private var launchError: String?
    // W5/A1: the clone-rename field (the tree had no app-rename
    // affordance — the settings rename is for data folders).
    @StateObject private var cloneNameInput = InputHelper()
    // A3-2: convert-to-standalone state.
    @State private var convertConfirm = false
    @State private var convertBusy = false
    @State private var convertError: String?

    private var appInfo: LCAppInfo { model.appInfo }
    private var bundleID: String { appInfo.bundleIdentifier() ?? "" }
    private var relativePath: String { appInfo.relativeBundlePath ?? "" }
    private var friendsMode: Bool { RafiSignMode.friendsModeEnabled }

    var body: some View {
        Section(header: Text("RafiSign")) {
            jitRow
            safeLaunchRow
            visualHideRow
            multitaskRow
            compatRow
            cloneRow
            cloneRenameRow
            convertRow
            snapshotsRow
            sourceRow
            updateRow
            if isErosionGuest {
                erosionCard
            }
        }
        .id(refreshToken)
        .onAppear {
            // 2.5.3: opening the panel reconciles the standalone
            // ledger against the system — a pending handoff whose
            // install landed is confirmed here, and a stale one is
            // pruned, before any of the convert row's claims render
            // from the refreshed state.
            if RafiSignStandaloneLedger.reconcile() { refreshToken += 1 }
        }
        .alert("تعذّر تشغيل التطبيق", isPresented: Binding(
            get: { launchError != nil },
            set: { if !$0 { launchError = nil } }
        )) {
            Button("زين") { launchError = nil }
        } message: {
            Text(launchError ?? "")
        }
    }

    /// M4: panel launches used to swallow every failure with try? —
    /// a failed launch (including the JIT-less signing class) showed
    /// nothing and recorded nothing. Failures now surface to the user
    /// and land in history with their classified error.
    private func launch(_ app: LCAppModel, forceJIT: Bool = false) {
        Task {
            do {
                try await app.runApp(forceJIT: forceJIT ? true : nil)
            } catch {
                let cls = RafiSignErrorClassifier.classify(error: error)
                RafiSignHistory.record(kind: "launch", outcome: "failed", errorClass: cls,
                                       detail: "\(app.appInfo.bundleIdentifier() ?? "?"): \(error.localizedDescription)")
                launchError = error.localizedDescription
            }
        }
    }

    // MARK: V2-1 one-tap JIT

    private var jitRow: some View {
        Group {
            if appInfo.isJITNeeded {
                Button {
                    launch(model, forceJIT: true)
                } label: {
                    Label("شغّل مع JIT", systemImage: "bolt")
                }
            }
        }
    }

    // MARK: F6b Safe Launch

    private var safeLaunchRow: some View {
        Button {
            RafiSignMode.armSafeLaunch(relativeBundlePath: relativePath)
            launch(model)
        } label: {
            Label("تشغيل آمن (بدون تعديلات هالمرة)", systemImage: "shield")
        }
    }

    // MARK: F7 visual hiding

    private var visualHideRow: some View {
        Toggle("إخفاء بصري من القائمة", isOn: Binding(
            get: { RafiSignVisualHiding.isHidden(relativeBundlePath: relativePath) },
            set: { RafiSignVisualHiding.setHidden($0, relativeBundlePath: relativePath); refreshToken += 1 }
        ))
    }

    // MARK: §2.8.3 per-guest multitask preference

    private var multitaskRow: some View {
        Group {
            if friendsMode {
                HStack {
                    Text("تعدد المهام لهذا التطبيق")
                    Spacer()
                    Text("تلقائي").foregroundStyle(.secondary)
                }
            } else {
                Picker("تعدد المهام لهذا التطبيق", selection: Binding(
                    get: { appInfo.multitaskSpecified.rawValue },
                    set: { newValue in
                        appInfo.multitaskSpecified = MultitaskSpecified(rawValue: newValue) ?? .default
                        appInfo.save()
                    }
                )) {
                    Text("تلقائي").tag(0)
                    Text("أبداً").tag(1)
                    Text("دائماً").tag(2)
                }
            }
            Text("تعدد المهام يحتاج التطبيق يكون مشترك (shared) — التحويل من إعدادات التطبيق فوك")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: V2-8 compatibility preset (Developer Mode; repair card offers it in both)
    // X3: the unused compatKey property was removed (the preset enum
    // keys itself).

    private var compatRow: some View {
        Group {
            if !friendsMode {
                Toggle("وضع التوافق", isOn: Binding(
                    get: { RafiSignCompatPreset.isOn(appInfo) },
                    set: { applyCompatPreset($0) }
                ))
                Text("التوافق يخدع فحوصات النسخة بس — إذا التطبيق يحتاج شي انشال من النظام صدك، ما يشتغل")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    func applyCompatPreset(_ on: Bool) {
        RafiSignCompatPreset.apply(on, to: appInfo)
        refreshToken += 1
    }

    // MARK: V2-2 clones

    private var cloneRow: some View {
        Group {
            Button {
                _ = RafiSignClones.clone(model)
                refreshToken += 1
            } label: {
                Label("سوِّ نسخة من التطبيق", systemImage: "plus.square.on.square")
            }
            let clones = sharedModel.apps.filter {
                $0.appInfo.bundleIdentifier() == bundleID && $0.appInfo.relativeBundlePath != relativePath
            }
            ForEach(clones, id: \.appInfo.relativeBundlePath) { clone in
                Button {
                    launch(clone)
                } label: {
                    // W5/A1: the derived presentation name — the
                    // old fallback printed the folder path.
                    Label("شغّل النسخة: \(RafiSignClones.presentationName(for: clone.appInfo, among: sharedModel.apps + sharedModel.hiddenApps))",
                          systemImage: "play.square")
                }
            }
        }
    }

    // MARK: W5/A1 — rename a clone

    /// Shown only when the viewed guest IS a clone: its list
    /// name becomes the user's own words (stored per folder in
    /// RafiSignClones). An empty entry changes nothing — the
    /// tree's text-field convention.
    private var cloneRenameRow: some View {
        Group {
            if RafiSignClones.isClone(appInfo) {
                Button {
                    Task {
                        let current = RafiSignClones.presentationName(
                            for: appInfo, among: sharedModel.apps + sharedModel.hiddenApps)
                        if let newName = await cloneNameInput.open(initVal: current), !newName.isEmpty {
                            RafiSignClones.setCustomName(newName, for: appInfo)
                            refreshToken += 1
                        }
                    }
                } label: {
                    Label("غيّر اسم النسخة", systemImage: "pencil")
                }
            }
        }
        .textFieldAlert(
            isPresented: $cloneNameInput.show,
            title: "اسم النسخة",
            text: $cloneNameInput.initVal,
            placeholder: "",
            action: { newText in
                cloneNameInput.close(result: newText!)
            },
            actionCancel: { _ in
                cloneNameInput.close(result: "")
            }
        )
    }

    // MARK: A3-2 — convert this guest to a standalone (real) app

    /// The ID the standalone install will actually occupy on the
    /// home screen: the bundle's own Info.plist CFBundleIdentifier —
    /// the same value the install sheet records from a staged IPA.
    /// (`appInfo.bundleIdentifier()` returns the ORIGINAL id when
    /// LC rewrote the plist id, which is not what gets installed.)
    private var standaloneBundleID: String {
        if let path = appInfo.bundlePath(),
           let id = RafiSignStandaloneConverter.plistBundleID(of: URL(fileURLWithPath: path)),
           !id.isEmpty {
            return id
        }
        return bundleID
    }

    /// The ledger's verification state for this guest's standalone
    /// (2.5.3): `.confirmed` only when the system itself says the
    /// bundle ID is installed as a real app; `.pending` while a
    /// handoff is still unverified; nil when never handed off.
    private var standaloneState: RafiSignStandaloneLedger.State? {
        RafiSignStandaloneLedger.state(for: standaloneBundleID)
    }

    private var confirmedStandalone: Bool { standaloneState == .confirmed }
    private var pendingStandalone: Bool { standaloneState == .pending }

    /// The quota guard, in the sheet's own accounting: a fresh
    /// conversion needs a free slot; re-converting an app that
    /// already has a ledger entry (verified install-over, or a
    /// retry of a pending handoff) needs none.
    private var convertBlockedByQuota: Bool {
        RafiSignStandaloneLedger.isFull && standaloneState == nil
    }

    private var convertRow: some View {
        Group {
            Button {
                convertConfirm = true
            } label: {
                Label(confirmedStandalone ? "أعد تثبيت النسخة الحقيقية"
                      : pendingStandalone ? "أعد محاولة التثبيت"
                      : "حوّل إلى تطبيق مستقل",
                      systemImage: "app.badge")
            }
            .disabled(convertBusy || convertBlockedByQuota)
            // The sheet's quota line, verbatim accounting.
            Text("التطبيقات الحقيقية: مستعمل \(RafiSignStandaloneLedger.usedSlots) من 3 — باقي \(RafiSignStandaloneLedger.remainingSlots)")
                .font(.footnote).foregroundStyle(.secondary)
            if convertBlockedByQuota {
                // The sheet's full-quota note, verbatim.
                Text("الحصّة مليانة — احذف تطبيق حقيقي أول، أو اختار داخل رافي ساين")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if confirmedStandalone {
                Text("هذا التطبيق مثبّت كتطبيق حقيقي على شاشتك الرئيسية — إعادة التحويل تثبّته من جديد فوق نفسه")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if pendingStandalone {
                // 2.5.3: a handoff is not an install — the pending
                // entry claims nothing and holds no slot.
                // 2.5.5 (audit-255 A): while the verification
                // channel is unavailable, the caption stops
                // promising an automatic confirmation and the
                // manual confirm is offered right here.
                Text(RafiSignStandaloneLedger.channelHealth == .unavailable
                     ? "انسلّم للمثبّت — التحقق التلقائي متعذّر على هذا الجهاز؛ إذا تثبّت عندك على الشاشة الرئيسية، أكّده"
                     : "انسلّم للمثبّت — بانتظار إتمام التثبيت")
                    .font(.footnote).foregroundStyle(.secondary)
                if RafiSignStandaloneLedger.channelHealth == .unavailable {
                    Button("أكّد التثبيت") {
                        RafiSignStandaloneLedger.confirmManually(bundleID: standaloneBundleID)
                        refreshToken += 1
                    }
                }
            }
            if convertBusy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("جاري التحويل…")
                }
            }
        }
        .confirmationDialog("تحويل «\(appInfo.displayName() ?? "")» إلى تطبيق مستقل؟",
                            isPresented: $convertConfirm, titleVisibility: .visible) {
            Button("حوّل") { runConversion() }
            Button("إلغاء", role: .cancel) {}
        } message: {
            // Stated BEFORE anything starts (A3-2): the standalone
            // is a fresh install — its data does not travel.
            // 2.5.5 (audit-255 B fix 3): and it ships without the
            // app's extensions — stated here, before the tap.
            Text("راح ينثبّت كتطبيق حقيقي على شاشتك الرئيسية وينحسب من حصّة التطبيقات الحقيقية. بياناته ما تنتقل — يبدي من الصفر، ونسخته داخل رافي ساين تبقى مثل ما هي. النسخة المستقلة تنثبّت بدون إضافات التطبيق (الودجت والمشاركة وسيري).")
        }
        .alert("تعذّر التحويل", isPresented: Binding(
            get: { convertError != nil },
            set: { if !$0 { convertError = nil } }
        )) {
            Button("زين") { convertError = nil }
        } message: {
            Text(convertError ?? "")
        }
    }

    private func runConversion() {
        convertBusy = true
        Task {
            do {
                try await RafiSignStandaloneConverter.convert(model)
                convertBusy = false
                refreshToken += 1
            } catch {
                convertBusy = false
                RafiSignHistory.record(kind: "install", outcome: "failed",
                                       detail: "\(standaloneBundleID): standalone conversion failed — \(error.localizedDescription)")
                convertError = error.localizedDescription
            }
        }
    }

    // MARK: F5 snapshots entry

    private var snapshotsRow: some View {
        NavigationLink {
            RafiSignSnapshotsView(model: model)
        } label: {
            Label("نسخ البيانات الاحتياطية", systemImage: "externaldrive")
        }
    }

    // MARK: F2 state + F4 signed-by

    private var sourceRow: some View {
        Group {
            if let record = RafiSignGuestSources.record(for: bundleID) {
                HStack {
                    Text("المصدر")
                    Spacer()
                    Text(sourceLabel(record.kind)).foregroundStyle(.secondary)
                }
                if let profile = record.signedByProfile {
                    HStack {
                        Text("انوقّع بحساب")
                        Spacer()
                        Text(profile).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("ما كو سجل مصدر — التطبيق يدار يدوياً")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Wave E (B3-3): this guest's update state

    /// The guest's own page carries its update state too: a stored
    /// offer becomes a one-tap «حدّث» (the same installOffer as
    /// everywhere — snapshot + rollback tracking included), and a
    /// tracked update that failed its first launch offers its
    /// rollback here as well as in the apps-list header.
    private var updateRow: some View {
        Group {
            if let offer = RafiSignUpdates.storedOffers().first(where: { $0.bundleID == bundleID }) {
                HStack {
                    Label("يوجد إصدار أحدث: \(offer.toVersion)", systemImage: "arrow.up.circle")
                    Spacer()
                    Button("حدّث") {
                        if RafiSignUpdates.installOffer(offer, apps: sharedModel.apps + sharedModel.hiddenApps) {
                            refreshToken += 1
                        }
                    }
                }
            }
            if let failure = RafiSignUpdateRollback.failure(for: bundleID) {
                HStack {
                    Label("النسخة الجديدة (\(failure.toVersion)) ما اشتغلت", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("ارجع للنسخة القديمة") {
                        if RafiSignUpdateRollback.rollback(bundleID: bundleID, apps: sharedModel.apps + sharedModel.hiddenApps) {
                            refreshToken += 1
                        }
                    }
                }
            }
        }
    }

    private func sourceLabel(_ kind: RafiSignGuestSourceKind) -> String {
        switch kind {
        case .catalog: return "كتالوج RafiSign"
        case .manualSource: return "مصدر يدوي"
        case .manualFile: return "ملف يدوي"
        }
    }

    // MARK: §1.7 «Erosion» profile card

    private var isErosionGuest: Bool {
        bundleID.lowercased().contains("erosion") || (appInfo.displayName() ?? "").lowercased().contains("erosion")
    }

    private var erosionChecklistKey: String { "RafiSignErosionChecklist:\(relativePath)" }

    private var erosionCard: some View {
        Group {
            Text("بروفايل Erosion: فعّل واجهة الآيباد آخر شي ولوحدها، وإعداد الدوك لا تطفيه أبداً.")
                .font(.subheadline)
            erosionItem("version", "الإصدار مثبّت 0.3.1 — لنظام 27.0 إلى 27.2.1 بس")
            erosionItem("ipadui", "واجهة الآيباد: تنفعّل آخر شي ولوحدها، بعد ما كل شي يستقر")
            erosionItem("dock", "إعداد الدوك داخل Erosion: ما ينطفي أبداً")
        }
    }

    private func erosionItem(_ id: String, _ text: String) -> some View {
        let store = UserDefaults.standard.dictionary(forKey: erosionChecklistKey) as? [String: Bool] ?? [:]
        return Toggle(text, isOn: Binding(
            get: { store[id] ?? false },
            set: { newValue in
                var updated = UserDefaults.standard.dictionary(forKey: erosionChecklistKey) as? [String: Bool] ?? [:]
                updated[id] = newValue
                UserDefaults.standard.set(updated, forKey: erosionChecklistKey)
                refreshToken += 1
            }
        ))
        .font(.subheadline)
    }
}

// MARK: - A3-2 standalone conversion engine

/// Converts an installed guest into a real (standalone) app by
/// running the SAME handoff the canonical install sheet's real
/// apply performs (RafiSignInstallSheet.swift, Stage 5 — the
/// sheet file is not edited here; its session's presenter lives
/// in the apps list and cannot be driven from this panel, so the
/// handoff is mirrored step for step while the entry points
/// themselves — the file-bookmark key, the standalone ledger,
/// `LCUtils.openSideStore` — are the shared machinery):
///
///   1. package the guest's bundle into an .ipa,
///   2. file bookmark into the app-group defaults
///      (`LCLaunchExtensionFileBookmark`),
///   3. `RafiSignStandaloneLedger.record` (a PENDING entry —
///      the handoff receipt, never the install receipt),
///   4. a history record, like every other install — outcome
///      "handed-off-pending", since nothing past this point is
///      verified by anyone,
///   5. the embedded installer launched with the file URL.
///
/// The guest is COPIED, never moved: its folder, its data
/// containers and its list entry stay exactly as they are. The
/// standalone starts with empty data — the panel's confirm dialog
/// says so before anything runs. The guest bundle on disk carries
/// no host binary patch (TweakLoader is dlopen'ed by the host
/// bootstrap at runtime, LCBootstrap.m), and the installer's own
/// signing replaces the guest signing, so the packaged bundle is
/// installable as-is.
enum RafiSignStandaloneConverter {
    enum ConversionError: LocalizedError {
        case noBundle
        case archiverUnavailable
        case repackageFailed
        case sanitizeLeak

        var errorDescription: String? {
            switch self {
            case .noBundle: return "ما لكينا ملفات التطبيق حتى نحوّله"
            case .archiverUnavailable, .repackageFailed: return "تعذّر تجهيز ملف التثبيت"
            case .sanitizeLeak: return "التحويل توقّف — بقايا صلاحيات ما نگدر ننقّيها من النسخة"
            }
        }
    }

    /// The bundle's own Info.plist CFBundleIdentifier — the ID a
    /// standalone install of this bundle will occupy.
    static func plistBundleID(of appURL: URL) -> String? {
        let plist = NSDictionary(contentsOfFile: appURL.appendingPathComponent("Info.plist").path)
        return plist?["CFBundleIdentifier"] as? String
    }

    static func convert(_ model: LCAppModel) async throws {
        let appInfo = model.appInfo
        guard let bundlePath = appInfo.bundlePath() else {
            throw ConversionError.noBundle
        }
        let appURL = URL(fileURLWithPath: bundlePath)
        let installID = plistBundleID(of: appURL) ?? appInfo.bundleIdentifier() ?? ""
        guard !installID.isEmpty else {
            throw ConversionError.noBundle
        }
        let name = appInfo.displayName() ?? installID
        let icon = appInfo.iconIsDarkIcon(false)

        // The packaging copies a full app bundle — keep it off the
        // main actor so the panel stays alive while it runs.
        let packaged = try await Task.detached(priority: .userInitiated) {
            try package(appURL: appURL)
        }.value
        let ipaURL = packaged.ipaURL

        let bookmark = try ipaURL.bookmarkData(
            options: URL.BookmarkCreationOptions(rawValue: 1 << 11),
            includingResourceValuesForKeys: nil,
            relativeTo: nil)
        LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionFileBookmark")
        RafiSignStandaloneLedger.record(bundleID: installID, name: name, icon: icon)
        RafiSignHistory.record(kind: "install", outcome: "handed-off-pending",
                               detail: "\(installID): real (standalone) install handed off, converted from the RafiSign guest\(packaged.sanitizeSuffix)")
        LCUtils.openSideStore(urlStr: ipaURL.absoluteString)
    }

    /// The sheet's `repackageIPA`, mirrored: Payload/<App>.app
    /// zipped by PKZipArchiver into an .ipa. One deliberate
    /// difference in the staged copy: it omits `LCAppInfo.plist` —
    /// RafiSign's own per-guest bookkeeping (containers,
    /// hidden/locked state), meaningless inside a standalone app.
    /// The guest's own folder is never touched. The .ipa lands in
    /// the temp directory (the sheet's handoff files live there
    /// too; the installer consumes the bookmark immediately).
    private static func package(appURL: URL) throws -> (ipaURL: URL, sanitizeSuffix: String) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("RafiSignConvert-\(UUID().uuidString)", isDirectory: true)
        let payloadDir = work.appendingPathComponent("Payload", isDirectory: true)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        let stagedApp = payloadDir.appendingPathComponent(appURL.lastPathComponent)
        try fm.copyItem(at: appURL, to: stagedApp)
        try? fm.removeItem(at: stagedApp.appendingPathComponent("LCAppInfo.plist"))

        // 2.5.5 (audit-255 B fix 3): the staged copy ships WITHOUT
        // its PlugIns. Extension points request capabilities even
        // with perfectly clean entitlement blobs — this bundle's
        // Intents extension derives a Siri request from its mere
        // presence — and upstream LC's own bundle-archiving code
        // deletes PlugIns wholesale for this class of reason
        // (LCUtils.m:528). The guest's own folder is never
        // touched; the confirm dialog says the standalone ships
        // without extensions (widgets/share/Siri).
        var sanitizeSuffix = ""
        if fm.fileExists(atPath: stagedApp.appendingPathComponent("PlugIns").path) {
            try? fm.removeItem(at: stagedApp.appendingPathComponent("PlugIns"))
            sanitizeSuffix += ", plugins=stripped"
        }

        // 2.5.2 standalone sanitizer (fix252-standalone.md §3.3):
        // the staged copy is what the installer will register with
        // Apple, so a garbage entitlement set is rewritten to the
        // free-team whitelist before archiving. The guest's own
        // folder is never touched — this runs on the staged copy
        // only. A clean set keeps the byte-identical handoff; a
        // sanitizer failure falls back to the untouched copy and
        // says so in the history record (§3.4).
        // 2.5.5 (audit-255 B): the sanitizer is fail-closed now —
        // it reads the DER slot as well as the XML one, treats
        // unreadable as dirty, and CONSTRUCTS the replacement
        // from the whitelist; the suffix carries the per-bundle
        // strip summary (verify-what-you-ship, fix 4).
        if RafiSignStandaloneSanitizer.needsSanitizing(appURL: stagedApp) {
            do {
                let report = try RafiSignStandaloneSanitizer.sanitizeAppBundle(at: stagedApp)
                sanitizeSuffix += report.historySuffix
            } catch {
                sanitizeSuffix += ", sanitize=failed-fallback"
            }
        }

        // 2.5.5 (audit-255 B fix 4): verify what we ship. Re-read
        // the staged bundle as the installer will see it; any
        // surviving non-whitelisted key (or a set that still
        // cannot be certified) refuses the handoff HERE, on the
        // record — not at Apple's portal as error -1.
        let leaks = RafiSignStandaloneSanitizer.verifyLeaks(appURL: stagedApp)
        if !leaks.isEmpty {
            RafiSignHistory.record(kind: "install", outcome: "refused",
                                   detail: "\(appURL.lastPathComponent): standalone handoff refused — sanitize=leak(\(leaks.joined(separator: "; ")))\(sanitizeSuffix)")
            throw ConversionError.sanitizeLeak
        }

        guard let archiverClass = NSClassFromString("PKZipArchiver") as? NSObject.Type else {
            throw ConversionError.archiverUnavailable
        }
        let archiver = archiverClass.init()
        let selector = NSSelectorFromString("zippedDataForURL:")
        guard archiver.responds(to: selector),
              let data = archiver.perform(selector, with: work)?.takeUnretainedValue() as? Data else {
            throw ConversionError.repackageFailed
        }
        let ipaURL = fm.temporaryDirectory.appendingPathComponent("RafiSignStandalone-\(UUID().uuidString).ipa")
        try data.write(to: ipaURL, options: .atomic)
        try? fm.removeItem(at: work)
        return (ipaURL, sanitizeSuffix)
    }
}

// MARK: - V2-8 preset engine (shared with the repair screen)

enum RafiSignCompatPreset {
    static func key(for appInfo: LCAppInfo) -> String {
        "RafiSignCompatPreset:\(appInfo.relativeBundlePath ?? "")"
    }

    static func isOn(_ appInfo: LCAppInfo) -> Bool {
        UserDefaults.standard.bool(forKey: key(for: appInfo))
    }

    static func apply(_ on: Bool, to appInfo: LCAppInfo) {
        let compatKey = key(for: appInfo)
        if on {
            // Record the pre-preset values so removal restores honestly.
            UserDefaults.standard.set(["spoof": appInfo.spoofSDKVersion, "classic": appInfo.classicMode],
                                      forKey: compatKey + ":prior")
            appInfo.spoofSDKVersion = true
            appInfo.classicMode = true
        } else {
            let prior = UserDefaults.standard.dictionary(forKey: compatKey + ":prior")
            appInfo.spoofSDKVersion = prior?["spoof"] as? Bool ?? true // upstream fresh-install default
            appInfo.classicMode = prior?["classic"] as? Bool ?? false
            UserDefaults.standard.removeObject(forKey: compatKey + ":prior")
        }
        appInfo.save()
        UserDefaults.standard.set(on, forKey: compatKey)
    }
}

// MARK: - F5 snapshots UI

struct RafiSignSnapshotsView: View {
    @ObservedObject var model: LCAppModel
    @State private var snapshots: [RafiSignSnapshot] = []

    private var bundleID: String { model.appInfo.bundleIdentifier() ?? "" }

    var body: some View {
        List {
            Section {
                Button {
                    _ = RafiSignSnapshots.createSnapshot(of: model)
                    reload()
                } label: {
                    Label("سوِّ نسخة احتياطية هسه", systemImage: "plus.circle")
                }
                Text("تنحفظ آخر نسختين + نسختين مثبّتات كحد أقصى لكل تطبيق")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section(header: Text("النسخ")) {
                if snapshots.isEmpty {
                    Text("ما كو نسخ بعد").foregroundStyle(.secondary)
                }
                ForEach(snapshots) { snapshot in
                    VStack(alignment: .leading) {
                        HStack {
                            Text(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))
                            if snapshot.pinned {
                                Image(systemName: "pin.fill").foregroundStyle(.orange)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: snapshot.sizeBytes, countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Button(snapshot.pinned ? "إلغاء التثبيت" : "ثبّت") {
                                RafiSignSnapshots.setPinned(snapshot, pinned: !snapshot.pinned)
                                reload()
                            }
                            .font(.caption)
                            Button("استرجع") {
                                _ = RafiSignSnapshots.restore(snapshot, into: model)
                                reload()
                            }
                            .font(.caption)
                            Button("احذف", role: .destructive) {
                                RafiSignSnapshots.delete(snapshot)
                                reload()
                            }
                            .font(.caption)
                        }
                    }
                }
            }
        }
        .navigationTitle("نسخ البيانات")
        .onAppear(perform: reload)
    }

    private func reload() {
        snapshots = RafiSignSnapshots.snapshots(for: bundleID)
    }
}
