//
//  RafiSignHomeViews.swift
//  RafiSign batch 1 — the apps-list header (F0 slot indicator, ladder
//  status, announcements strip, cap-gate card), the F7 hidden-apps
//  overflow, and the F4 profiles view.
//

import SwiftUI

// MARK: - Apps-list header

struct RafiSignStatusHeader: View {
    @EnvironmentObject var sharedModel: SharedModel
    @ObservedObject private var capGate = RafiSignCapGate.shared
    @State private var report: RafiSignHealthReport?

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

            if let report, let days = report.daysRemaining {
                HStack {
                    Image(systemName: report.tier.isUrgent ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                        .foregroundStyle(report.tier.isUrgent ? .orange : .green)
                    Text("الشهادة: باقي \(String(format: "%.1f", days)) يوم")
                        .font(.subheadline)
                    Spacer()
                    NavigationLink("إصلاح") { RafiSignRepairView() }
                        .font(.subheadline)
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

            // RafiSign 2.5.0 (Wave B): the host-restart
            // restoration offer (P3) and the host-UI door to the
            // guest switcher (§5.2 Option 1).
            RafiSignRestorationCard()
            if #available(iOS 16.1, *) {
                RafiSignLiveGuestsHeaderRow()
            }
        }
        .padding(.horizontal)
        .onAppear { report = RafiSignHealth.evaluate(apps: apps) }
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
        .onAppear { entries = RafiSignMultitaskCaps.restorationList }
    }

    private func displayName(for entry: RafiSignMultitaskCaps.StageEntry) -> String {
        MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: entry.relativePath)?.appInfo.displayName() ?? entry.bundleID
    }

    private func relaunch() {
        let toRelaunch = entries
        RafiSignMultitaskCaps.clearRestorationList()
        entries = []
        for entry in toRelaunch {
            guard let model = MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: entry.relativePath) else { continue }
            Task { try? await model.runApp(multitask: true, containerFolderName: entry.dataUUID) }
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
                            .font(.subheadline)
                        Spacer()
                    }
                }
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
