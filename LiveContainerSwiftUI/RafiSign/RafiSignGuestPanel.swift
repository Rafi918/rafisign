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
import UniformTypeIdentifiers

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
    // 2.5.6: guests installed before original-IPA retention have
    // no pristine source to rebuild from; the conversion then
    // asks the user to provide the original IPA file.
    @State private var convertNeedsIPA = false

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
            Text("راح ينثبّت كتطبيق حقيقي على شاشتك الرئيسية وينحسب من حصّة التطبيقات الحقيقية. بياناته ما تنتقل — يبدي من الصفر، ونسخته داخل رافي ساين تبقى مثل ما هي. النسخة المستقلة تنثبّت بدون إضافات التطبيق (الودجت والمشاركة وسيري). للتطبيقات المثبّتة قبل 2.5.6: راح ينطلب ملف الـIPA الأصلي بعد التأكيد، لأن نسختها الأصلية ما كانت تنحفظ.")
        }
        .alert("تعذّر التحويل", isPresented: Binding(
            get: { convertError != nil },
            set: { if !$0 { convertError = nil } }
        )) {
            Button("زين") { convertError = nil }
        } message: {
            Text(convertError ?? "")
        }
        .fileImporter(isPresented: $convertNeedsIPA, allowedContentTypes: [.ipa, .tipa]) { result in
            if case .success(let urls) = result, let url = urls.first {
                performConversion(providedIPA: url)
            }
        }
    }

    private func runConversion() {
        // 2.5.6: guests installed before original-IPA retention
        // have no pristine source to rebuild from — ask the user
        // for the original IPA file first; the conversion then
        // proceeds identically.
        guard RafiSignStandaloneConverter.retainedIPAURL(for: model) != nil else {
            convertNeedsIPA = true
            return
        }
        performConversion(providedIPA: nil)
    }

    private func performConversion(providedIPA: URL?) {
        convertBusy = true
        Task {
            do {
                try await RafiSignStandaloneConverter.convert(model, providedIPA: providedIPA)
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
/// says so before anything runs.
///
/// 2.5.6 (audit-256 Q2): the package is NOT built from the
/// guest's on-disk bundle. LC's install-time patch rewrites the
/// guest executable into a dylib (LCMachOUtils LCPatchExecSlice:
/// filetype MH_DYLIB, TweakLoader load command, shrunken
/// __PAGEZERO), and installd refuses such a binary as a
/// standalone app ("does not contain any code that is runnable
/// on this device" — the 2026-12-05 YouTube conversion). The
/// package is rebuilt from the guest's ORIGINAL IPA instead:
/// the copy the install sheet retains next to the guest
/// (LCAppInfo.originalSourceIPAName), or a file the user
/// provides for guests installed before 2.5.6. A Mach-O guard
/// in the pipeline refuses any staged executable that is not
/// MH_EXECUTE, so a patched binary can never be handed off
/// again.
enum RafiSignStandaloneConverter {
    enum ConversionError: LocalizedError {
        case noBundle
        case archiverUnavailable
        case repackageFailed
        case sanitizeLeak
        case originalIPAMissing
        case patchedExecutable

        var errorDescription: String? {
            switch self {
            case .noBundle: return "ما لكينا ملفات التطبيق حتى نحوّله"
            case .archiverUnavailable, .repackageFailed: return "تعذّر تجهيز ملف التثبيت"
            case .sanitizeLeak: return "التحويل توقّف — بقايا صلاحيات ما نگدر ننقّيها من النسخة"
            case .originalIPAMissing: return "ما لكينا النسخة الأصلية من ملف التثبيت — اختار ملف الـIPA الأصلي حتى نحوّله"
            case .patchedExecutable: return "الملف التنفيذي بهاي النسخة معدّل للعمل داخل الحاوية وما يصلح كتطبيق مستقل — وفّر نسخة أصلية نظيفة من الـIPA"
            }
        }
    }

    /// The bundle's own Info.plist CFBundleIdentifier — the ID a
    /// standalone install of this bundle will occupy.
    static func plistBundleID(of appURL: URL) -> String? {
        let plist = NSDictionary(contentsOfFile: appURL.appendingPathComponent("Info.plist").path)
        return plist?["CFBundleIdentifier"] as? String
    }

    /// The guest's retained ORIGINAL IPA (2.5.6): the install
    /// sheet copies the source IPA next to the guest's bundle
    /// folder at install time and records its file name in
    /// LCAppInfo.plist. The deterministic name is also tried, in
    /// case the plist record was lost.
    static func retainedIPAURL(for model: LCAppModel) -> URL? {
        let appInfo = model.appInfo
        guard let bundlePath = appInfo.bundlePath() else { return nil }
        let bundleURL = URL(fileURLWithPath: bundlePath)
        let parent = bundleURL.deletingLastPathComponent()
        var candidates: [String] = []
        if let recorded = appInfo.originalSourceIPAName, !recorded.isEmpty {
            candidates.append(recorded)
        }
        candidates.append("\(bundleURL.lastPathComponent).source.ipa")
        for name in candidates {
            let url = parent.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    static func convert(_ model: LCAppModel, providedIPA: URL? = nil) async throws {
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

        // 2.5.6: package from the ORIGINAL IPA — the retained
        // copy, or the file the user just provided — never from
        // the guest's patched on-disk bundle.
        guard let sourceIPA = providedIPA ?? retainedIPAURL(for: model) else {
            throw ConversionError.originalIPAMissing
        }
        let accessed = sourceIPA.startAccessingSecurityScopedResource()
        defer { if accessed { sourceIPA.stopAccessingSecurityScopedResource() } }

        // The packaging copies a full app bundle — keep it off the
        // main actor so the panel stays alive while it runs.
        let packaged = try await Task.detached(priority: .userInitiated) {
            try package(sourceIPA: sourceIPA)
        }.value
        let ipaURL = packaged.ipaURL

        let bookmark = try ipaURL.bookmarkData(
            options: URL.BookmarkCreationOptions(rawValue: 1 << 11),
            includingResourceValuesForKeys: nil,
            relativeTo: nil)
        LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionFileBookmark")
        RafiSignStandaloneLedger.record(bundleID: installID, name: name, icon: icon)
        RafiSignHistory.record(kind: "install", outcome: "handed-off-pending",
                               detail: "\(installID): real (standalone) install handed off, rebuilt from the original IPA\(packaged.sanitizeSuffix)")
        LCUtils.openSideStore(urlStr: ipaURL.absoluteString)
    }

    /// Rebuild the standalone .ipa from the guest's ORIGINAL IPA:
    /// extract it (the same extractor the install sheet uses),
    /// stage its Payload app, and run the same strip / sanitize /
    /// verify pipeline — plus the 2.5.6 Mach-O guard — before
    /// zipping with PKZipArchiver. The staged copy omits
    /// `LCAppInfo.plist` (RafiSign's per-guest bookkeeping,
    /// meaningless inside a standalone app) in case the provided
    /// file was itself exported from a container. The guest's own
    /// folder is never touched. The .ipa lands in the temp
    /// directory (the sheet's handoff files live there too; the
    /// installer consumes the bookmark immediately).
    private static func package(sourceIPA: URL) throws -> (ipaURL: URL, sanitizeSuffix: String) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("RafiSignConvert-\(UUID().uuidString)", isDirectory: true)
        let payloadDir = work.appendingPathComponent("Payload", isDirectory: true)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)

        let extractDir = work.appendingPathComponent("Extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let extractProgress = Progress(totalUnitCount: 100)
        guard extract(sourceIPA.path, extractDir.path, extractProgress) == 0,
              let payloadContents = try? fm.contentsOfDirectory(atPath: extractDir.appendingPathComponent("Payload").path),
              let appName = payloadContents.first(where: { $0.hasSuffix(".app") }) else {
            throw ConversionError.repackageFailed
        }
        let stagedApp = payloadDir.appendingPathComponent(appName)
        try fm.copyItem(at: extractDir.appendingPathComponent("Payload").appendingPathComponent(appName), to: stagedApp)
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
                                   detail: "\(appName): standalone handoff refused — sanitize=leak(\(leaks.joined(separator: "; ")))\(sanitizeSuffix)")
            throw ConversionError.sanitizeLeak
        }

        // 2.5.6 (audit-256 Q2): verify the shipped executable is
        // runnable code. LC's install-time patch turns a guest's
        // main executable into a dylib, and installd refuses
        // those; the staged copy must carry an MH_EXECUTE slice.
        // Anything else — all-dylib, unreadable, unparseable —
        // refuses the handoff HERE, like the leak check above,
        // not at installd.
        guard mainExecutableIsRunnable(stagedApp) else {
            RafiSignHistory.record(kind: "install", outcome: "refused",
                                   detail: "\(appName): standalone handoff refused — main executable is not MH_EXECUTE (patched dylib or unreadable)\(sanitizeSuffix)")
            throw ConversionError.patchedExecutable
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

    /// Whether the bundle's main executable carries at least one
    /// MH_EXECUTE slice. Fail-closed: a missing plist entry, an
    /// unreadable file, or an unparseable header all count as not
    /// runnable — the same discipline as the sanitizer.
    private static func mainExecutableIsRunnable(_ appURL: URL) -> Bool {
        guard let plist = NSDictionary(contentsOfFile: appURL.appendingPathComponent("Info.plist").path),
              let execName = plist["CFBundleExecutable"] as? String else {
            return false
        }
        return machOFiletypes(at: appURL.appendingPathComponent(execName)).contains(2) // MH_EXECUTE
    }

    /// The Mach-O filetype of every slice in the file at `url`
    /// (thin or fat), read from the slice headers only — the file
    /// itself is never fully loaded. Returns [] when nothing
    /// parseable is found.
    private static func machOFiletypes(at url: URL) -> [UInt32] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        func read(_ offset: UInt64, _ count: Int) -> [UInt8]? {
            do {
                try handle.seek(toOffset: offset)
                guard let d = try handle.read(upToCount: count), d.count == count else { return nil }
                return [UInt8](d)
            } catch {
                return nil
            }
        }
        func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
            (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
        }
        func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
            UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
        }
        guard let magic = read(0, 4) else { return [] }
        let magicBE = be32(magic, 0)
        if magicBE == 0xcafebabe || magicBE == 0xcafebabf { // FAT_MAGIC / FAT_MAGIC_64
            let is64 = magicBE == 0xcafebabf
            guard let fatHeader = read(0, 8) else { return [] }
            let sliceCount = min(be32(fatHeader, 4), 16)
            let archSize = is64 ? 32 : 20
            var types: [UInt32] = []
            for i in 0..<sliceCount {
                guard let arch = read(UInt64(8 + Int(i) * archSize), archSize) else { continue }
                let sliceOffset: UInt64 = is64
                    ? (UInt64(be32(arch, 8)) << 32) | UInt64(be32(arch, 12))
                    : UInt64(be32(arch, 8))
                // A slice header is little-endian on every
                // supported architecture; filetype sits at byte 12.
                if let slice = read(sliceOffset, 16) {
                    types.append(le32(slice, 12))
                }
            }
            return types
        }
        let magicLE = le32(magic, 0)
        if magicLE == 0xfeedfacf || magicLE == 0xfeedface { // MH_MAGIC_64 / MH_MAGIC
            guard let header = read(0, 16) else { return [] }
            return [le32(header, 12)]
        }
        return []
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
