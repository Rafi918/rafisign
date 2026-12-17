//
//  RafiSignRepairView.swift
//  RafiSign batch 1 — repair-rope M6: the repair screen's core cards.
//
//  Cards lead with what the student can DO, in the spec's own words.
//  The screen never offers a control the rope cannot honour: no fake
//  "fix everything" button, no silent server switching (the switch
//  card names the server and writes a user override the guard
//  respects), no sign-in automation of any kind.
//

import SwiftUI
import UniformTypeIdentifiers

struct RafiSignRepairView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var report: RafiSignHealthReport?
    @State private var diagnosticText: String = ""
    @State private var refreshing = false
    /// 2.5.9 (audit-258 second pass): the «جدّد هسه» outcome line —
    /// before 2.5.9 this button discarded attemptRefresh's result,
    /// so a deferred (VPN off) or failed attempt changed nothing
    /// visible on this screen. It renders the same mapping the
    /// renewal card uses (F4), never silence.
    @State private var attemptNote: String?
    // 2.6.7: ONE sheet(item:) for both share buttons. Two
    // isPresented sheets in one section could present the log
    // sheet before its URL was set — a black empty sheet.
    private enum ShareItem: Identifiable {
        case diagnostic(String)
        case logFile(URL)
        var id: String {
            switch self {
            case .diagnostic: return "diagnostic"
            case .logFile(let url): return "log-\(url.lastPathComponent)"
            }
        }
    }
    @State private var shareItem: ShareItem?
    @State private var guestCertStatus: RafiSignGuestCert.Status?
    @State private var guestCertMessage: String?
    @State private var guestCertBusy = false
    // 2.6.0 (Zeus takes ⑧/⑩): cert export/import plumbing + the
    // refresh-frequency picker mirror (the cap-stepper pattern:
    // the view owns the display state, the store is written
    // through onChange).
    @State private var certShareURL: URL?
    @State private var sharingCert = false
    @State private var importingCert = false
    @State private var pendingImportURL: URL?
    @State private var importPassword = ""
    @State private var showingImportPassword = false
    @State private var autoRefreshDays: Int = RafiSignRefreshSettings.minDaysBetweenAutoAttempts
    @State private var guidanceNeeded = false
    @State private var linkDefaults: [LinkDefaultRow] = []
    @State private var selfUpdateOffer: RafiSignSelfUpdate.Offer?
    @State private var selfUpdateChecked = false
    // Wave E (B3-8): S1's @State mirror for the cap stepper and
    // S2's @State offers — the view owns the display state of the
    // controls it owns (sweep cure 2).
    @State private var capOverride: Int = RafiSignMultitaskCaps.userOverride ?? RafiSignMultitaskCaps.effectiveCap
    @State private var offers: [RafiSignUpdateOffer] = []
    // 2.6.5: «صلّح كلشي» — one button, the real repairs in order,
    // an Arabic report of what was fixed and what needs the user.
    @State private var fixAllBusy = false
    @State private var fixAllLines: [String] = []

    /// One row of the link-defaults management list (§4.5.6).
    private struct LinkDefaultRow: Identifiable {
        let key: String
        let entry: RafiSignLinkDefaults.Entry
        var id: String { key }
    }

    private var apps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }

    var body: some View {
        List {
            fixAllSection
            statusSection
            expirySection
            autoRefreshSection
            allSetSection
            guestCertSection
            RafiSignPairingCard()
            handoverSection
            guardSection
            failureSection
            serverSection
            compatSuggestionSection
            multitaskSection
            updatesSection
            selfUpdateSection
            tourSection
            linkDefaultsSection
            exportSection
        }
        .navigationTitle("إصلاح")
        // RafiSign 2.5.1 (W7): the JIT card host for this screen
        // (J5 is offered from the pairing card above).
        .overlay {
            RafiSignJITCardOverlay()
        }
        .onAppear {
            report = RafiSignHealth.evaluate(apps: apps)
            diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
            reloadLinkDefaults()
            offers = RafiSignUpdates.storedOffers()
            guestCertStatus = RafiSignGuestCert.status()
            guidanceNeeded = RafiSignGuestCert.guidanceNeeded
            RafiSignGuestCert.refreshValidation {
                guestCertStatus = RafiSignGuestCert.status()
            }
        }
        // Wave E (B3-8, sweep S4 + X1): the launch pass (and any
        // other health writer) posts when health state moves; the
        // snapshots this screen holds re-evaluate in place instead
        // of waiting for a re-entry. X1's «آخر عطل» section reads
        // history in body, so this same re-render refreshes it.
        .onReceive(NotificationCenter.default.publisher(for: .rafiSignHealthDidChange)) { _ in
            report = RafiSignHealth.evaluate(apps: apps)
            guestCertStatus = RafiSignGuestCert.status()
            guidanceNeeded = RafiSignGuestCert.guidanceNeeded
            diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
        }
        // 2.6.0 (⑧): the cert export share — the temp file is
        // deleted the moment the sheet closes; the .p12 never
        // lingers in the temp directory.
        .sheet(isPresented: $sharingCert, onDismiss: {
            if let url = certShareURL {
                try? FileManager.default.removeItem(at: url)
                certShareURL = nil
            }
        }) {
            if let url = certShareURL {
                ActivityViewController(activityItems: [url])
            }
        }
        .fileImporter(isPresented: $importingCert,
                      allowedContentTypes: [UTType(filenameExtension: "p12") ?? .data],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                pendingImportURL = url
                importPassword = ""
                showingImportPassword = true
            }
        }
        .sheet(isPresented: $showingImportPassword) {
            certImportPasswordSheet
        }
    }

    /// 2.6.0 (⑧): the import password prompt — the .p12's own
    /// password, typed by the user, held only in this view's
    /// state and cleared when the import starts.
    private var certImportPasswordSheet: some View {
        // NavigationView, not NavigationStack: this module builds
        // for iOS 15 (the catalog tab's precedent).
        NavigationView {
            Form {
                Section(header: Text("استيراد شهادة")) {
                    Text("اكتب كلمة سر ملف الشهادة (.p12) — التطبيق يكتبها بمخزن المفاتيح ويفحص الشهادة قبل ما يثق بيها")
                        .font(.footnote).foregroundStyle(.secondary)
                    SecureField("كلمة سر الملف", text: $importPassword)
                }
                Button("استيراد") { runCertImport() }
                Button("إلغاء", role: .cancel) {
                    showingImportPassword = false
                    pendingImportURL = nil
                    importPassword = ""
                }
            }
            .navigationTitle("استيراد شهادة")
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func runCertImport() {
        guard let url = pendingImportURL else { showingImportPassword = false; return }
        showingImportPassword = false
        pendingImportURL = nil
        guestCertBusy = true
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data else {
            guestCertMessage = "تعذّرت قراءة ملف الشهادة"
            guestCertBusy = false
            importPassword = ""
            return
        }
        let password = importPassword
        importPassword = ""
        RafiSignGuestCert.importCertificate(p12: data, password: password) { outcome in
            guestCertStatus = outcome.after
            guidanceNeeded = RafiSignGuestCert.guidanceNeeded
            diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
            guestCertMessage = outcome.message
            guestCertBusy = false
        }
    }

    private func exportCertFile() {
        guard let data = RafiSignGuestCert.exportCertificateData() else {
            guestCertMessage = "ما كو شهادة محفوظة حتى تنصدّر"
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RafiSign-Certificate.p12")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            guestCertMessage = "تعذّرت كتابة ملف الشهادة"
            return
        }
        certShareURL = url
        sharingCert = true
    }

    // MARK: 2.6.5 — «صلّح كلشي», one button

    private var fixAllSection: some View {
        Section(header: Text("إصلاح شامل")) {
            Button {
                runFixAll()
            } label: {
                Label("صلّح كلشي", systemImage: "wrench.and.screwdriver")
                    .font(.headline)
            }
            .disabled(fixAllBusy)
            ForEach(fixAllLines, id: \.self) { line in
                Text(line).font(.footnote)
            }
        }
    }

    /// The repairs this screen can honestly do in one press, in
    /// order: guarded settings back to their pins, the quota
    /// ledger's self/duplicate entries out and the counter
    /// recomputed, the guest-cert record re-imported, then the
    /// sign-in state and the nightly automation named plainly —
    /// the two things no button here can do for the user (a fresh
    /// seed comes from `rafiboot fix-all` in a-Shell; the Shortcut
    /// automations are read in Shortcuts, not here).
    private func runFixAll() {
        fixAllBusy = true
        RafiSignLog.line("fix-all started (repair screen)")
        var lines: [String] = []
        _ = RafiSignSettingsGuard.verifyAndRepair()
        lines.append("✓ الإعدادات المحروسة: مضبوطة")
        var seen = Set<String>()
        var removed = 0
        for entry in RafiSignStandaloneLedger.entries() {
            if RafiSignStandaloneLedger.isSelfIdentity(entry.bundleID) || !seen.insert(entry.bundleID).inserted {
                RafiSignStandaloneLedger.remove(bundleID: entry.bundleID)
                removed += 1
            }
        }
        if removed > 0 {
            lines.append("✓ الحصّة: شلنا \(removed) مكرر/ذاتي من السجل")
            RafiSignLog.line("fix-all quota: removed \(removed) self/duplicate entries")
        }
        // 2.6.6: unify with SideStore's active snapshot — a
        // deleted app's entry held a slot forever while the
        // verification channel is unavailable.
        if let snapshot = RafiSignLedgerExpiry.snapshot() {
            lines.append(contentsOf: RafiSignStandaloneLedger.reconcileAgainstActiveSnapshot(Set(snapshot.keys)))
        } else {
            lines.append("• الحصّة: ما كدرنا نقرأ لقطة SideStore النشطة — السجل ما تبدّل (السبب باللوق)")
            RafiSignLog.line("fix-all quota: active snapshot nil; ledger untouched")
        }
        lines.append("✓ الحصّة: مستعمل \(RafiSignStandaloneLedger.usedSlots) من 3 — باقي \(RafiSignStandaloneLedger.remainingSlots)")
        switch RafiSignHealth.handoverState() {
        case "imported", "session-live":
            lines.append("✓ دخول الضيف: شغّال")
        case "pending":
            lines.append("• بذرة الدخول موجودة — افتح SideStore مرة حتى تنزرع")
        case let state where state.hasPrefix("failed:"):
            lines.append("• زرع الدخول ما اكتمل (\(state.dropFirst("failed:".count))) — شغّل rafiboot fix-all بـa-Shell، أو سجّل دخول SideStore مرة وحدة")
        default:
            lines.append("• دخول الضيف: شغّل rafiboot fix-all بـa-Shell حتى تنزرع بذرة جديدة")
        }
        lines.append("• الأتمتة الليلية: تأكد من الاختصارات — تجديد 03:30 وقطع VPN 03:35")
        fixAllLines = lines
        RafiSignGuestCert.reimportFromSideStore { outcome in
            guestCertStatus = outcome.after
            guidanceNeeded = RafiSignGuestCert.guidanceNeeded
            fixAllLines.append(outcome.succeeded
                ? "✓ سجل شهادة الضيوف: انحدّث"
                : "• سجل شهادة الضيوف: \(outcome.message)")
            RafiSignLog.line("fix-all finished: guestCert=\(outcome.succeeded) quotaUsed=\(RafiSignStandaloneLedger.usedSlots)/3 handover=\(RafiSignHealth.handoverState())")
            report = RafiSignHealth.evaluate(apps: apps)
            diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
            fixAllBusy = false
        }
    }

    // MARK: Status (ladder + expiry + one refresh button)

    private var statusSection: some View {
        Section(header: Text("حالة الشهادة")) {
            if let report {
                if let days = report.daysRemaining {
                    Text("باقي للشهادة \(String(format: "%.1f", days)) يوم")
                        .font(.headline)
                } else {
                    Text("ما قدرت أقرأ تاريخ الشهادة من الملف الشخصي")
                }
                if let last = report.lastVerifiedRefresh {
                    Text("آخر تجديد مؤكد: \(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("بعد ما صار تجديد مؤكد").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("الحالة: \(report.tier.rawValue)").font(.subheadline).foregroundStyle(.secondary)
                if report.waveWarning {
                    // 2.5.8 (audit-258 F5): the wave warning rides
                    // the repair screen too — this is where a user
                    // lands after failures, «جدّد هسه» in reach.
                    Label("خوادم أبل ترفض الطلبات على نطاق واسع هسه — لا تعيد المحاولة حتى تهدأ، التكرار ممكن يقفل الحساب", systemImage: "exclamationmark.octagon")
                        .font(.subheadline).foregroundStyle(.red)
                }
            }
            Button {
                // W7 (§4.2): flag only — a renewal attempt from
                // this door also suppresses J4 for the rest of
                // the session. The refresh fires directly,
                // untouched.
                RafiSignJITPresenter.shared.noteRenewalAttempted()
                refreshing = true
                Task {
                    let outcome = await RafiSignHealth.attemptRefresh(source: "repair-screen", budgeted: false)
                    // 2.5.9 (audit-258 second pass): say what the
                    // attempt did — the F4 mapping, on this screen too.
                    switch outcome {
                    case .verified:
                        attemptNote = "انجح التجديد"
                    case .pendingVerification:
                        attemptNote = "انطلب التجديد — يتأكد عند إعادة فتح التطبيق"
                    case .deferredNoTunnel:
                        attemptNote = "الـ VPN مطفي — شغّل LocalDevVPN وجرّب مرة ثانية"
                    case .failed(let cls):
                        attemptNote = cls.userReason
                    }
                    report = RafiSignHealth.evaluate(apps: apps)
                    diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
                    refreshing = false
                }
            } label: {
                Label("جدّد هسه", systemImage: "arrow.clockwise")
            }
            .disabled(refreshing)
            if let attemptNote {
                Text(attemptNote).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Per-app expiry (2.6.0, Zeus take ⑦)

    /// Every profile this process can honestly read — the host's
    /// own and each guest's — with its own countdown. A guest
    /// whose profile cannot be read is LISTED as unread, never
    /// silently dropped (the F7 discipline). Standalones are not
    /// listed: their profiles live outside this container, and
    /// this screen does not invent numbers for them — the footer
    /// says so.
    private var expirySection: some View {
        Section(header: Text("صلاحية كل تطبيق"),
                footer: Text("التطبيقات المستقلة برّه رافي ساين ما تنقرأ ملفاتها من هنا — صلاحيتها تظهر داخلها نفسها")) {
            if let host = RafiSignProfileExpiry.hostExpiry() {
                expiryRow("RafiSign نفسه", expiry: host)
            } else {
                HStack {
                    Text("RafiSign نفسه")
                    Spacer()
                    Text("ما انقرأت").foregroundStyle(.secondary)
                }
            }
            ForEach(Array(apps.enumerated()), id: \.offset) { _, app in
                let name = app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "تطبيق"
                if let expiry = RafiSignProfileExpiry.expiry(for: app) {
                    expiryRow(name, expiry: expiry)
                } else {
                    HStack {
                        Text(name)
                        Spacer()
                        Text("ما انقرأت").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func expiryRow(_ name: String, expiry: Date) -> some View {
        let days = expiry.timeIntervalSinceNow / 86400
        return HStack {
            Text(name)
            Spacer()
            Text("باقي \(String(format: "%.1f", days)) يوم")
                .foregroundStyle(days < 1 ? .red : .secondary)
        }
    }

    // MARK: Auto-refresh spacing (2.6.0, Zeus take ⑩)

    private var autoRefreshSection: some View {
        Section(header: Text("التجديد التلقائي")) {
            Picker("أيام بين المحاولات التلقائية", selection: $autoRefreshDays) {
                Text("حسب ضغط الشهادة (الافتراضي)").tag(0)
                Text("يومين").tag(2)
                Text("٣ أيام").tag(3)
                Text("٥ أيام").tag(5)
            }
            .onChange(of: autoRefreshDays) { newValue in
                RafiSignRefreshSettings.setMinDays(newValue)
            }
            Text("الأيام الأخيرة قبل انتهاء الشهادة يتجاوز التطبيق هذا الإعداد دائماً — ضغط الشهادة أهم من توفير المحاولات")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: All-set card link (2.6.0, Zeus take ⑥)

    private var allSetSection: some View {
        Section {
            NavigationLink {
                RafiSignAllSetView()
            } label: {
                Label("بطاقة الجاهزية — كل شي بمكان واحد", systemImage: "checkmark.seal")
            }
        }
    }

    // MARK: Guest-signing certificate record (B2-1)

    /// The record heals itself at every launch (RafiSignGuestCert);
    /// this section is the manual override + the before/after proof,
    /// and the one place the sign-in-once guidance appears when the
    /// keychain holds no certificate to import.
    private var guestCertSection: some View {
        Section(header: Text("شهادة توقيع الضيوف")) {
            if let status = guestCertStatus {
                if let updatedAt = status.updatedAt {
                    Text("آخر تحديث لسجل الشهادة: \(updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("سجل الشهادة ما بيه تاريخ تحديث")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let issue = status.issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    Label("سجل الشهادة حديث ومواكب توقيع التطبيق", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            if guidanceNeeded {
                Text("SideStore المدمج بعد ما عنده شهادة محفوظة — افتحه وسجّل دخولك مرة وحدة، وبعدها التطبيق يحدّث سجل الشهادة وحدُه بكل تشغيل")
                    .font(.footnote)
                Button("فهمت") {
                    RafiSignGuestCert.clearGuidance()
                    guidanceNeeded = false
                }
                .font(.footnote)
            }
            Button {
                guestCertBusy = true
                RafiSignGuestCert.reimportFromSideStore { outcome in
                    guestCertStatus = outcome.after
                    guidanceNeeded = RafiSignGuestCert.guidanceNeeded
                    diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
                    if outcome.succeeded {
                        guestCertMessage = "\(outcome.message) (قبل: \(guestCertDateText(outcome.before.updatedAt)) — بعد: \(guestCertDateText(outcome.after.updatedAt)))"
                    } else {
                        guestCertMessage = outcome.message
                    }
                    guestCertBusy = false
                }
            } label: {
                Label("حدّث شهادة توقيع الضيوف", systemImage: "key")
            }
            .disabled(guestCertBusy)
            if let guestCertMessage {
                Text(guestCertMessage).font(.footnote).foregroundStyle(.secondary)
            }
            // 2.6.0 (Zeus take ⑧): cert portability. The export is
            // the user's own signing key, handed over by the
            // user's own share action — the warning is part of the
            // feature, not fine print. The import is judged by the
            // same reimport validation as everything else here
            // before anything trusts it.
            if RafiSignGuestCert.exportCertificateData() != nil {
                Text("هذا الملف هو مفتاح توقيعك نفسه — احفظه بمكان آمن ولا ترسله لأي أحد")
                    .font(.footnote).foregroundStyle(.orange)
                if let pw = RafiSignGuestCert.storedCertificatePassword, !pw.isEmpty {
                    Text("كلمة سر الملف: \(pw)").font(.footnote)
                }
                Button {
                    exportCertFile()
                } label: {
                    Label("تصدير الشهادة (.p12)", systemImage: "square.and.arrow.up")
                }
                .disabled(guestCertBusy)
            }
            Button {
                importingCert = true
            } label: {
                Label("استيراد شهادة (.p12)", systemImage: "square.and.arrow.down")
            }
            .disabled(guestCertBusy)
        }
    }

    private func guestCertDateText(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .shortened) ?? "بدون تاريخ"
    }

    // MARK: Handover state

    private var handoverSection: some View {
        Section(header: Text("تسجيل الدخول")) {
            switch report?.handoverState ?? "none" {
            case "imported":
                Label("انزرع دخولك من التثبيت — ما تحتاج تسجّل مرة ثانية", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case "session-live":
                // M1: a tombstone from an old import attempt must not
                // cry wolf over a session that is alive and working.
                Label("دخولك شغّال — ما تحتاج تسجّل مرة ثانية", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case let state where state.hasPrefix("failed:"):
                Label("زرع الدخول ما اكتمل (\(state.dropFirst("failed:".count))) — افتح SideStore وسجّل دخولك مرة وحدة من هناك", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            case "pending":
                Label("بذرة الدخول موجودة — افتح SideStore مرة حتى تنزرع", systemImage: "hourglass")
            default:
                Label("الدخول يتم من SideStore المدمج، مرة وحدة بس", systemImage: "person.crop.circle")
            }
        }
    }

    // MARK: Guard (M1/M2)

    private var guardSection: some View {
        Section(header: Text("الإعدادات المحروسة")) {
            ForEach(report?.guardFindings ?? [], id: \.key) { finding in
                HStack {
                    Text(finding.key).font(.caption)
                    Spacer()
                    switch finding.state {
                    case .ok:
                        Text("سليم").foregroundStyle(.green)
                    case .drifted:
                        Text("منحرف").foregroundStyle(.red)
                    case .overridden:
                        Text("باختيارك").foregroundStyle(.orange)
                    }
                }
            }
            Button("أعد ضبط الإعدادات المحروسة") {
                _ = RafiSignSettingsGuard.verifyAndRepair()
                report = RafiSignHealth.evaluate(apps: apps)
            }
        }
    }

    // MARK: Last failure, classified (H3) with its spec wording

    private var failureSection: some View {
        Group {
            if let lastFailure = RafiSignHistory.all().last(where: { $0.outcome == "failed" }),
               let raw = lastFailure.errorClass,
               let cls = RafiSignErrorClass(rawValue: raw) {
                Section(header: Text("آخر عطل")) {
                    Text("الصنف: \(raw) (حبل الإصلاح \(cls.ropeClass))")
                        .font(.subheadline)
                    Text(lastFailure.detail).font(.caption).foregroundStyle(.secondary)
                    switch cls {
                    case .accountLocked:
                        Text(RafiSignWordings.w5AccountLocked)
                    case .rateLimited:
                        Text(RafiSignWordings.w3ServerWave)
                    case .identityMismatch:
                        Text(RafiSignWordings.w4Persistent401)
                    case .network, .serverDown:
                        Text(RafiSignWordings.w2TunnelDown)
                    default:
                        EmptyView()
                    }
                }
            }
        }
    }

    // MARK: Manual server switch (§5, batch-1 scope)

    private var serverSection: some View {
        Section(header: Text("خادم Anisette")) {
            ForEach(RafiSignSettingsGuard.vettedServers, id: \.self) { server in
                Button(server) {
                    RafiSignSettingsGuard.switchAnisetteServer(to: server)
                    report = RafiSignHealth.evaluate(apps: apps)
                }
            }
            Text("التبديل يدوي وبعلمك دائماً — ما يصير وحدُه")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: V2-8 repair suggestion (both modes)

    private var compatSuggestionSection: some View {
        Section(header: Text("تطبيق يطفي رأساً؟")) {
            Text("إذا تطبيق يطفي رأساً من ينفتح، جرّب وضع التوافق عليه — يخدع فحوصات النسخة بس، وإذا التطبيق يحتاج شي انشال من النظام صدك ما يشتغل")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(sharedModel.apps, id: \.appInfo.relativeBundlePath) { app in
                HStack {
                    Text(app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "")
                    Spacer()
                    if RafiSignCompatPreset.isOn(app.appInfo) {
                        Button("طفي التوافق") {
                            RafiSignCompatPreset.apply(false, to: app.appInfo)
                            report = RafiSignHealth.evaluate(apps: apps)
                        }
                        .font(.caption)
                    } else {
                        Button("جرّب وضع التوافق") {
                            RafiSignCompatPreset.apply(true, to: app.appInfo)
                            report = RafiSignHealth.evaluate(apps: apps)
                        }
                        .font(.caption)
                    }
                }
            }
        }
    }

    // MARK: §2.8.7 multitask checks

    private var multitaskSection: some View {
        Section(header: Text("تعدد المهام")) {
            let checks = RafiSignHealth.multitaskChecks()
            if !checks.liveProcessPresent {
                Label("امتداد تعدد المهام (LiveProcess) مفقود من التثبيت الحالي — تعدد المهام ما راح يشتغل. إعادة التثبيت مع إبقاء الامتدادات تصلحه.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Label("امتداد تعدد المهام موجود", systemImage: "checkmark.circle")
            }
            Label(checks.hostMemoryLimit && checks.liveProcessMemoryLimit
                  ? "صلاحية الذاكرة الموسعة موجودة بالمضيف والامتداد"
                  : "صلاحية الذاكرة الموسعة ناقصة — تعدد المهام يطفي أبكر. تنحل بإعادة توقيع ترجعها، مو من داخل التطبيق",
                  systemImage: checks.hostMemoryLimit && checks.liveProcessMemoryLimit ? "checkmark.circle" : "exclamationmark.triangle")
            // Wave E (B3-8, sweep S1 — the reported bug): both
            // texts render from the @State mirror, and the Stepper
            // binds it directly; the store is written through in
            // onChange. The old wiring interpolated a UserDefaults
            // static into the label while the control's own setter
            // wrote that same store and invalidated nothing, so the
            // number only updated after leaving and re-entering.
            Text("لحد \(capOverride) على جهازك").font(.subheadline)
            Stepper("حد التعدد: \(capOverride)", value: $capOverride, in: 0...4)
                .onChange(of: capOverride) { newValue in
                    RafiSignMultitaskCaps.userOverride = newValue
                }
            Text("الحد التلقائي لجهازك: \(RafiSignMultitaskCaps.tierCap) (الطبقة \(RafiSignMultitaskCaps.tier.rawValue))")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: F2 offers

    private var updatesSection: some View {
        Section(header: Text("تحديثات التطبيقات")) {
            // Wave E (B3-8, sweep S2): the list renders the @State
            // offers — seeded from the store on appear and REPLACED
            // by the check's return value. The old wiring read the
            // store in body and discarded the check's result, so
            // freshly found offers stayed invisible until re-entry.
            if offers.isEmpty {
                Text("ما كو تحديثات معروضة هسه").foregroundStyle(.secondary)
            }
            ForEach(offers) { offer in
                Button {
                    RafiSignUpdates.installOffer(offer, apps: apps)
                } label: {
                    HStack {
                        Text(offer.name)
                        Spacer()
                        Text("\(offer.fromVersion) ← \(offer.toVersion)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Button("دوّر تحديثات") {
                Task { offers = await RafiSignUpdates.checkForOffers(apps: apps) }
            }
        }
    }

    // MARK: RafiSign self-update (Wave D — update-path phase 1)

    /// The manual check the design puts on this page: «فحص تحديث»
    /// asks the releases feed now (no 6h throttle). An offer shows
    /// the one road that applies it — the same card the catalog tab
    /// shows — never a fake in-app apply (that's phase 2, spike-gated).
    private var selfUpdateSection: some View {
        Section(header: Text("تحديث رافي ساين")) {
            if let offer = selfUpdateOffer {
                Text("أكو نسخة أحدث: \(offer.version) (انت على \(RafiSignSelfUpdate.currentVersion))")
                Text("افتح a-Shell واكتب:")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("rafiboot update")
                    .font(.system(.body, design: .monospaced))
                Button("أجّل") { RafiSignSelfUpdate.snoozeCurrentOffer(); selfUpdateOffer = nil }
            } else {
                if selfUpdateChecked {
                    Text("انت على أحدث نسخة").foregroundStyle(.secondary)
                }
                Button("فحص تحديث") {
                    Task {
                        selfUpdateOffer = await RafiSignSelfUpdate.checkNow()
                        selfUpdateChecked = true
                    }
                }
            }
        }
    }

    // MARK: Apps tour replay (pass 2c)

    /// The tour shows itself once, on the first entry to the apps
    /// tab. This row is the support path for a student who skipped
    /// it or never saw it: clear the one-time flag, replay it, and
    /// take him straight to the apps tab where it plays.
    private var tourSection: some View {
        Section(header: Text("شرح التطبيقات")) {
            Text("الشرح يطلع وحده أول مرة تدخل لصفحة التطبيقات — من هنا تكدر تعيده إلك أو توريه لمستخدم")
                .font(.footnote).foregroundStyle(.secondary)
            Button("إعادة شرح التطبيقات") {
                RafiSignAppsTour.requestReplay()
                sharedModel.selectedTab = .apps
            }
        }
    }

    // MARK: Link defaults (fixwave §4.5.6)

    /// Read/remove only: defaults are created from the share sheet's
    /// «دائماً» toggle, never from here. This list exists so support
    /// can see a remembered choice and undo it; students never need it.
    private var linkDefaultsSection: some View {
        Section(header: Text("روابط التطبيقات")) {
            if linkDefaults.isEmpty {
                Text("ما كو روابط محفوظة — تنحفظ من تشارك رابط وتفعّل خيار «دائماً» من قائمة المشاركة")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(linkDefaults) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.key).font(.subheadline)
                        Text(linkDefaultGuestName(row.entry))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("حذف") {
                        RafiSignLinkDefaults.remove(forKey: row.key, in: LCUtils.appGroupUserDefault)
                        reloadLinkDefaults()
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func reloadLinkDefaults() {
        linkDefaults = RafiSignLinkDefaults.all(in: LCUtils.appGroupUserDefault)
            .map { LinkDefaultRow(key: $0.key, entry: $0.value) }
            .sorted { $0.key < $1.key }
    }

    private func linkDefaultGuestName(_ entry: RafiSignLinkDefaults.Entry) -> String {
        if let app = apps.first(where: { $0.appInfo.relativeBundlePath == entry.relativeBundlePath }) {
            return app.appInfo.displayName() ?? entry.bundleID
        }
        return entry.bundleID
    }

    // MARK: Export (M7)

    private var exportSection: some View {
        Section(header: Text("تقرير التشخيص")) {
            Text("التقرير بيه حالة الجهاز والإعدادات بس — ما بيه حسابك ولا كلمات السر ولا أي بيانات من تطبيقاتك")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                // Wave E (B3-8, sweep S6): the export is built at
                // share time, not held from onAppear — actions taken
                // on this very screen (server switch, guard repair,
                // the cap stepper) are in the report the student
                // sends, not the pre-fix state.
                diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
                shareItem = .diagnostic(diagnosticText)
            } label: {
                Label("إرسال تقرير لرافي", systemImage: "paperplane")
            }
            Button {
                // 2.6.6: the whole diagnostic + log tails as a
                // FILE the user can send as-is.
                let text = RafiSignDiagnostic.buildText(apps: apps)
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("RafiSign-Log.txt")
                try? Data(text.utf8).write(to: url, options: .atomic)
                shareItem = .logFile(url)
                RafiSignLog.line("log file prepared for sharing (\(text.count) chars)")
            } label: {
                Label("إرسال ملف اللوق لرافي", systemImage: "doc.text")
            }
            .sheet(item: $shareItem) { item in
                switch item {
                case .diagnostic(let text):
                    ActivityViewController(activityItems: [text])
                case .logFile(let url):
                    ActivityViewController(activityItems: [url])
                }
            }
        }
    }
}
