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
        }
        .padding(.horizontal)
        .onAppear { report = RafiSignHealth.evaluate(apps: apps) }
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
