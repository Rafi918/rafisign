//
//  RafiSignHomeViews.swift
//  RafiSign batch 1 — the apps-list header (F0 slot indicator, ladder
//  status, announcements strip, cap-gate card), the F7 hidden-apps
//  overflow, and the F4 profiles view.
//

import SwiftUI

// MARK: - W7 guides door (Apps tab)

/// RafiSign 2.5.1 (W7): the «شلون أسوي…؟» header row — the guides
/// section's primary door, hosted at the very top of the Apps tab
/// (LCAppListView's LazyVStack, above the status header). A quiet
/// card in the header family's style; the destination is the task
/// picker, not a wall of reference text (design §3.1).
struct RafiSignGuidesHeaderRow: View {
    var body: some View {
        NavigationLink {
            RafiSignGuidesView()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.circle")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("شلون أسوي…؟")
                        .font(.subheadline.weight(.semibold))
                    Text("شرح خطوة بخطوة لأي شي تريد تسويه")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}

// MARK: - Apps-list header

struct RafiSignStatusHeader: View {
    @EnvironmentObject var sharedModel: SharedModel
    @ObservedObject private var capGate = RafiSignCapGate.shared
    @ObservedObject private var renewal = RafiSignRenewalController.shared
    @State private var report: RafiSignHealthReport?
    // Wave E: the post-update rollback offer (B3-3) and the
    // first-launch self-check card (Muse's addition b), both
    // refreshed on appear and whenever health state moves.
    @State private var rollbackFailure: RafiSignUpdateRollback.Pending?
    @State private var selfCheck: RafiSignSelfCheck.Stored?

    private var apps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // M2: this counts routing pins whose app is present as a
            // guest — it is NOT the account's standalone slot usage.
            // Standalone installs live outside the container and
            // cannot be enumerated from inside it (the host itself
            // never appears in the guest list), so the batch-1
            // "external slots n/3" label claimed a measurement this
            // code cannot make.
            let installed = Set(apps.compactMap { $0.appInfo.bundleIdentifier() })
            let used = RafiSignStandalonePins.externalSlotsUsed(installedBundleIDs: installed)
            Text("تطبيقات مربوطة بخانات التوجيه: \(used)")
                .font(.caption).foregroundStyle(.secondary)

            // Wave E (B3-5): the health pill — cert days (true
            // expiry) + last verified renewal outcome + guest-cert
            // state, colours from the watchdog ladder, data ONLY
            // from RafiSignHealth's report (no new source of
            // truth). B3-7's renewal button rides directly under
            // it, by the cert-days line as specified.
            if let report {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: report.tier.isUrgent ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                            .foregroundStyle(pillColor(report.tier))
                        if let days = report.daysRemaining {
                            Text("الشهادة: باقي \(String(format: "%.1f", days)) يوم")
                                .font(.subheadline)
                        } else {
                            Text("الشهادة: ما انقرأت")
                                .font(.subheadline)
                        }
                        Spacer()
                        NavigationLink("إصلاح") { RafiSignRepairView() }
                            .font(.subheadline)
                    }
                    if let last = report.lastVerifiedRefresh {
                        Text("آخر تجديد مؤكد: \(last.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("بعد ما صار تجديد مؤكد")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let issue = report.guestCertIssue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    } else {
                        Label("شهادة توقيع الضيوف: سليمة", systemImage: "checkmark.circle")
                            .font(.caption).foregroundStyle(.green)
                    }
                    if report.waveWarning {
                        // 2.5.8 (audit-258 F5): Apple's servers are
                        // refusing broadly — say so, and say stop.
                        // Retrying through a wave is how accounts
                        // reach the -20209 lock.
                        Label("خوادم أبل ترفض الطلبات على نطاق واسع هسه — لا تعيد المحاولة حتى تهدأ، التكرار ممكن يقفل الحساب", systemImage: "exclamationmark.octagon")
                            .font(.caption).foregroundStyle(.red)
                    }
                    renewalRow
                }
            }

            ForEach(RafiSignCatalog.announcements()) { announcement in
                Label(announcement.titleAr, systemImage: "megaphone")
                    .font(.caption)
                    .foregroundStyle(announcement.level == "warn" ? .orange : .secondary)
            }

            if let notice = capGate.notice {
                HStack {
                    Text(notice).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("زين") { capGate.notice = nil }.font(.caption)
                }
            }

            if let pending = capGate.pending {
                VStack(alignment: .leading, spacing: 6) {
                    Text("جهازك يوصل لحد \(pending.cap) سوه — أسدّ \(pending.oldest.bundleID) وأفتح \(pending.newGuestName)؟")
                        .font(.subheadline)
                    HStack {
                        Button("اي، سدّ وافتح") {
                            RafiSignMultitaskCaps.evict(pending.oldest)
                            capGate.pending = nil
                            pending.relaunch()
                        }
                        Button("لا", role: .cancel) { capGate.pending = nil }
                    }
                    .font(.subheadline)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            }

            // Wave E (Muse's addition b): the first-launch
            // self-check result, shown once until acknowledged.
            if let check = selfCheck, !check.acknowledged {
                VStack(alignment: .leading, spacing: 4) {
                    Label(check.passed ? "فحص أول تشغيل: كلشي سليم" : "فحص أول تشغيل: أكو شي يحتاج انتباه",
                          systemImage: check.passed ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(check.passed ? .green : .orange)
                    ForEach(check.lines, id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        if !check.passed {
                            NavigationLink("إصلاح") { RafiSignRepairView() }
                                .font(.caption)
                        }
                        Button("زين") {
                            RafiSignSelfCheck.acknowledge()
                            selfCheck = RafiSignSelfCheck.stored()
                        }
                        .font(.caption)
                    }
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(8)
            }

            // Wave E (B3-3): a tracked update whose new build died
            // on its first launch offers its one-tap rollback here.
            if let failure = rollbackFailure {
                VStack(alignment: .leading, spacing: 6) {
                    Text("النسخة الجديدة من \(rollbackName(failure)) ما اشتغلت من أول تشغيل")
                        .font(.subheadline)
                    HStack {
                        Button("ارجع للنسخة القديمة") {
                            if RafiSignUpdateRollback.rollback(bundleID: failure.bundleID, apps: apps) {
                                rollbackFailure = nil
                            }
                        }
                        Button("تجاهل", role: .cancel) {
                            RafiSignUpdateRollback.dismiss(bundleID: failure.bundleID)
                            rollbackFailure = nil
                        }
                    }
                    .font(.subheadline)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            }

            // RafiSign 2.5.0 (Wave B): the host-restart
            // restoration offer (P3) and the host-UI door to the
            // guest switcher (§5.2 Option 1).
            RafiSignRestorationCard()
            if #available(iOS 16.1, *) {
                RafiSignLiveGuestsHeaderRow()
            }
            RafiSignRealAppsSection()
        }
        .padding(.horizontal)
        .onAppear {
            refreshReport()
            RafiSignUpdateRollback.evaluate(apps: apps)
            refreshWaveECards()
        }
        // Wave E (B3-8, sweep S3): the launch refresh pass lands
        // seconds after this header first appears and moves the
        // very numbers it shows; the health writers now post, and
        // the header re-evaluates in place instead of showing the
        // pre-refresh snapshot until the tab is re-entered.
        .onReceive(NotificationCenter.default.publisher(for: .rafiSignHealthDidChange)) { _ in
            refreshReport()
            RafiSignUpdateRollback.evaluate(apps: apps)
            refreshWaveECards()
        }
    }

    /// Every report this header lands goes through here, so the
    /// J4 hook (W7) sits at the pill's own evaluation site: the
    /// first time the report enters the ≤2-day tier while the
    /// user is on this tab, the cert-expiring card is offered.
    /// The presenter's guards make repeat evaluations harmless.
    private func refreshReport() {
        let evaluated = RafiSignHealth.evaluate(apps: apps)
        report = evaluated
        RafiSignJITCards.considerCertExpiring(report: evaluated)
    }

    private func refreshWaveECards() {
        selfCheck = RafiSignSelfCheck.stored()
        rollbackFailure = RafiSignUpdateRollback.firstFailure()
    }

    private func rollbackName(_ failure: RafiSignUpdateRollback.Pending) -> String {
        apps.first(where: { $0.appInfo.bundleIdentifier() == failure.bundleID })?
            .appInfo.displayName() ?? failure.bundleID
    }

    /// The watchdog ladder's colours for the B3-5 pill: calm/watch
    /// green, warn orange, urge/critical/expired red.
    private func pillColor(_ tier: RafiSignLadderTier) -> Color {
        switch tier {
        case .calm, .watch: return .green
        case .warn: return .orange
        case .urge, .critical, .expired: return .red
        case .unknown: return .secondary
        }
    }

    // MARK: B3-7 — renewal from the main interface

    /// The «جدّد الشهادة هسه» button and its states. The flow
    /// itself (tunnel check, one attempt, the pending round-trip)
    /// lives in RafiSignRenewalController; this row only renders
    /// its phase.
    @ViewBuilder
    private var renewalRow: some View {
        switch renewal.phase {
        case .idle:
            Button("جدّد الشهادة هسه") {
                // W7 (§4.2): flag only — a renewal attempt
                // suppresses J4 for the rest of the session. The
                // flow itself fires directly, untouched: no card
                // is ever presented from this handler.
                RafiSignJITPresenter.shared.noteRenewalAttempted()
                renewal.startRenewal(apps: apps)
            }
            .font(.subheadline)
        case .working:
            HStack(spacing: 6) {
                ProgressView()
                Text("جاري التجديد…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .tunnelDown:
            VStack(alignment: .leading, spacing: 4) {
                Text(RafiSignWordings.w2TunnelDown)
                    .font(.caption).foregroundStyle(.orange)
                Button("زين") { renewal.dismissResult() }
                    .font(.caption)
            }
        case .done(let message):
            HStack(spacing: 6) {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
                Button("زين") { renewal.dismissResult() }
                    .font(.caption)
            }
        case .failed(let message):
            HStack(spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                Button("زين") { renewal.dismissResult() }
                    .font(.caption)
            }
        case .awaitingVerification(let message):
            // 2.5.7 (audit-257): requested, not yet judged — a
            // neutral clock, never the green check (not verified)
            // and never the warning triangle (not failed).
            HStack(spacing: 6) {
                Label(message, systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
                Button("زين") { renewal.dismissResult() }
                    .font(.caption)
            }
        }
    }
}

// MARK: - Wave B (round-5 P3): host-restart restoration offer

/// Shown in the apps-list header when the previous host
/// generation ended with guests on stage whose processes are
/// gone. Relaunching re-opens exactly those guests in their
/// existing containers — the session shape is restored; the
/// processes are new, which is all any app can do after a host
/// death (round-5 §6.5).
struct RafiSignRestorationCard: View {
    @State private var entries: [RafiSignMultitaskCaps.StageEntry] = []
    // RafiSign 2.5.4 (audit-254 D2): the "card shown" record
    // fires once per card lifetime, not on every appearance.
    @State private var loggedShown = false

    var body: some View {
        Group {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("قبل ما ينسد التطبيق آخر مرة، هذني الضيوف كانوا مفتوحين:")
                        .font(.subheadline)
                    ForEach(entries, id: \.dataUUID) { entry in
                        Text(displayName(for: entry))
                            .font(.subheadline)
                    }
                    HStack {
                        Button("افتحهم") { relaunch() }
                        Button("تجاهل", role: .cancel) {
                            // RafiSign 2.5.4 (audit-254 D2): a
                            // dismissal consumes the offer too —
                            // record it, so the export separates
                            // "offered and declined" from "never
                            // offered".
                            RafiSignHistory.record(kind: "multitask", outcome: "info",
                                                   detail: "restoration dismissed: \(entries.map(\.bundleID).joined(separator: ",")) left unrestored")
                            RafiSignMultitaskCaps.clearRestorationList()
                            entries = []
                        }
                    }
                    .font(.subheadline)
                }
                .padding(8)
                .background(Color.blue.opacity(0.10))
                .cornerRadius(8)
            }
        }
        .onAppear {
            entries = RafiSignMultitaskCaps.restorationList
            // RafiSign 2.5.4 (audit-254 D2): record the offer
            // itself — paired with beginGeneration's "restoration
            // armed" line and the consumption records in
            // relaunch()/the dismiss action, the next export can
            // follow an offer from armed to shown to consumed (or
            // stranded at any step).
            if !entries.isEmpty && !loggedShown {
                loggedShown = true
                RafiSignHistory.record(kind: "multitask", outcome: "info",
                                       detail: "restoration card shown: \(entries.map(\.bundleID).joined(separator: ","))")
            }
        }
    }

    private func displayName(for entry: RafiSignMultitaskCaps.StageEntry) -> String {
        MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: entry.relativePath)?.appInfo.displayName() ?? entry.bundleID
    }

    private func relaunch() {
        let toRelaunch = entries
        // RafiSign 2.5.4 (audit-254 D2): record the consumption
        // before the list is cleared — after this line the offer
        // no longer exists anywhere, and the record is the only
        // proof it was taken.
        RafiSignHistory.record(kind: "multitask", outcome: "info",
                               detail: "restoration consumed: relaunching \(toRelaunch.map(\.bundleID).joined(separator: ",")) from the apps-list card")
        RafiSignMultitaskCaps.clearRestorationList()
        entries = []
        for entry in toRelaunch {
            guard let model = MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: entry.relativePath) else { continue }
            Task { try? await model.runApp(multitask: true, containerFolderName: entry.dataUUID) }
        }
    }
}

// MARK: - Wave C ledger management (giant audit F-1)

/// The standalone ledger's management surface — the section the
/// ledger's own header comment always pointed at. Lists the
/// ledger's entries straight from RafiSignStandaloneLedger —
/// CONFIRMED installs and, labelled as such, PENDING handoffs —
/// each with a remove action wired to the ledger's remove()
/// (which also deletes the entry's stored icon, so no orphaned
/// icon files). Since 2.5.3 the reconcile (launch + this
/// section's own appear) prunes phantoms and deleted apps by
/// itself WHEN the verification channel is healthy; since 2.5.5
/// (audit-255 A) the channel is entitlement-gated on this device
/// class, so pending rows here carry the manual path instead —
/// «أكّد التثبيت» on the user's own word, «شيل» as the override —
/// and because the sheet's quota counter reads the ledger live (no
/// cached copy), the count is truthful again the moment an entry
/// is confirmed or removed. Shown only while entries exist.
struct RafiSignRealAppsSection: View {
    @State private var entries: [RafiSignStandaloneLedger.Entry] = []

    var body: some View {
        Group {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("التطبيقات الحقيقية")
                        .font(.subheadline)
                    ForEach(entries) { entry in
                        HStack(spacing: 8) {
                            if let icon = RafiSignStandaloneLedger.icon(for: entry.bundleID) {
                                Image(uiImage: icon)
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                    .cornerRadius(6)
                            } else {
                                Image(systemName: "app")
                                    .frame(width: 28, height: 28)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .font(.subheadline)
                                if entry.state == .pending {
                                    // 2.5.3: an unverified handoff is
                                    // listed for transparency, labelled
                                    // as what it is — never as a real
                                    // install.
                                    // 2.5.5 (audit-255 A): while the
                                    // verification channel is
                                    // unavailable the caption stops
                                    // promising an automatic
                                    // confirmation that cannot come,
                                    // and points at the manual path.
                                    Text(RafiSignStandaloneLedger.channelHealth == .unavailable
                                         ? "انسلّم للمثبّت — التحقق التلقائي متعذّر على هذا الجهاز؛ إذا تثبّت عندك على الشاشة الرئيسية، أكّده من هنا"
                                         : "انسلّم للمثبّت — بانتظار إتمام التثبيت")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if entry.state == .pending {
                                // 2.5.5 (audit-255 A): the manual
                                // confirm — the user's own word that
                                // the install landed; the entry then
                                // counts exactly like a
                                // system-confirmed one.
                                Button("أكّد التثبيت") {
                                    RafiSignStandaloneLedger.confirmManually(bundleID: entry.bundleID)
                                    entries = RafiSignStandaloneLedger.entries()
                                }
                                .font(.subheadline)
                            }
                            Button("شيل") {
                                RafiSignStandaloneLedger.remove(bundleID: entry.bundleID)
                                entries = RafiSignStandaloneLedger.entries()
                            }
                            .font(.subheadline)
                        }
                    }
                    Text("إذا حذفت تطبيق من الشاشة الرئيسية، شيله من هنا حتى يبقى عدّاد التطبيقات الحقيقية صحيح")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(8)
            }
        }
        .onAppear {
            // 2.5.3: reconcile first, then list what survives —
            // the section never shows a phantom as a real app.
            RafiSignStandaloneLedger.reconcile()
            entries = RafiSignStandaloneLedger.entries()
        }
    }
}

// MARK: - Wave B (round-5 §5.2): live-guests door to the switcher

/// The host-UI door to RafiSignGuestSwitcherView: a header row
/// that exists only while at least one guest is provably live,
/// so the switcher is discoverable from the apps list as well as
/// from inside a running guest.
@available(iOS 16.1, *)
struct RafiSignLiveGuestsHeaderRow: View {
    @State private var showSwitcher = false
    @State private var tick = 0

    private var liveCount: Int {
        _ = tick // re-read the live registry on every refresh tick
        return AppSceneViewController.liveGuestViewControllers().filter { $0.isAppRunning }.count
    }

    var body: some View {
        Group {
            if liveCount > 0 {
                Button {
                    showSwitcher = true
                } label: {
                    HStack {
                        Image(systemName: "rectangle.stack")
                        Text("ضيوف شغالين هسه: \(liveCount) — بدّل بينهم")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                    }
                    // W5: full primary contrast — 2.5.0 rendered
                    // this row in the faint accent tint, the same
                    // family as the switcher's dead-looking rows.
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showSwitcher) {
                    RafiSignGuestSwitcherView(currentDataUUID: nil)
                }
            }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            tick += 1
        }
    }
}

// MARK: - F7 overflow: visually hidden guests

struct RafiSignHiddenAppsView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var refreshToken = 0

    var body: some View {
        List {
            Section {
                Text("هاي التطبيقات مخفية بصرياً بس — لا مقفلة ولا محمية. الإظهار يرجعها للقائمة رأساً")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            let hidden = sharedModel.apps.filter {
                RafiSignVisualHiding.isHidden(relativeBundlePath: $0.appInfo.relativeBundlePath ?? "")
            }
            if hidden.isEmpty {
                Text("ما كو تطبيقات مخفية").foregroundStyle(.secondary)
            }
            ForEach(hidden, id: \.appInfo.relativeBundlePath) { app in
                HStack {
                    Text(app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "")
                    Spacer()
                    Button("أظهر") {
                        RafiSignVisualHiding.setHidden(false, relativeBundlePath: app.appInfo.relativeBundlePath ?? "")
                        refreshToken += 1
                    }
                }
            }
        }
        .id(refreshToken)
        .navigationTitle("التطبيقات المخفية")
    }
}

// MARK: - F4 profiles (Developer surface; countdown line stays visible)

struct RafiSignProfilesView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var profiles: [RafiSignProfile] = []
    @State private var newName: String = ""
    @State private var switchMessage: String?

    private var apps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }

    var body: some View {
        List {
            if let expiry = RafiSignProfileExpiry.effectiveExpiry(apps: apps) {
                Section {
                    Text("الشهادة الحالية تنتهي \(expiry.formatted(date: .abbreviated, time: .shortened))")
                        .font(.subheadline)
                }
            }
            Section(header: Text("الحسابات")) {
                ForEach(profiles) { profile in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(profile.name)
                            if RafiSignProfiles.activeID == profile.id {
                                Text("الحالي").font(.caption).foregroundStyle(.green)
                            }
                        }
                        Spacer()
                        if RafiSignProfiles.activeID != profile.id {
                            Button("بدّل") {
                                let steps = RafiSignProfiles.beginSwitch(to: profile)
                                if steps.contains(.needsGuestVerification) {
                                    switchMessage = "انحفظ الحالي وانسترجعت ملفات «\(profile.name)». افتح SideStore: إذا طلع حساب ثاني، سجّل خروج وادخل بحساب هالبروفايل مرة وحدة — بعدها الفحص يتحقق وحدُه"
                                }
                                reload()
                            }
                            .font(.subheadline)
                        }
                        Button("احذف", role: .destructive) {
                            RafiSignProfiles.delete(profile)
                            reload()
                        }
                        .font(.subheadline)
                    }
                }
                if let switchMessage {
                    Text(switchMessage).font(.footnote).foregroundStyle(.orange)
                }
            }
            Section(header: Text("بروفايل جديد من الحالة الحالية")) {
                TextField("اسم البروفايل", text: $newName)
                Button("احفظ") {
                    guard !newName.isEmpty else { return }
                    _ = RafiSignProfiles.capture(name: newName)
                    newName = ""
                    reload()
                }
                .disabled(profiles.count >= RafiSignProfiles.maxProfiles)
                Text("الحد الأقصى \(RafiSignProfiles.maxProfiles) بروفايلات")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("الحسابات")
        .onAppear(perform: reload)
    }

    private func reload() {
        profiles = RafiSignProfiles.all()
    }
}

// MARK: - F0 standalone pins editor (Developer Mode surface)

struct RafiSignPinsView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var pins: [String] = []

    var body: some View {
        List {
            Section {
                Text("الخانة الأولى مثبّتة على RafiSign نفسه دائماً — هي حبل الرجعة الأخير، ما تنشال ولا تتبدل")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Text("١")
                    Text(RafiSignStandalonePins.selfBundleID)
                        .font(.caption)
                    Spacer()
                    Text("مثبّتة").foregroundStyle(.green)
                }
            }
            Section(header: Text("الخانة الثانية والثالثة")) {
                ForEach(1..<3, id: \.self) { slot in
                    Picker("خانة \(slot + 1)", selection: Binding(
                        get: { pins.indices.contains(slot) ? pins[slot] : "" },
                        set: { newValue in
                            RafiSignStandalonePins.setPin(slot: slot, bundleID: newValue)
                            pins = RafiSignStandalonePins.pins()
                        }
                    )) {
                        Text("فارغة").tag("")
                        ForEach(sharedModel.apps, id: \.appInfo.relativeBundlePath) { app in
                            if let bundleID = app.appInfo.bundleIdentifier() {
                                Text(app.appInfo.displayName() ?? bundleID).tag(bundleID)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("الخانات الخارجية")
        .onAppear { pins = RafiSignStandalonePins.pins() }
    }
}
