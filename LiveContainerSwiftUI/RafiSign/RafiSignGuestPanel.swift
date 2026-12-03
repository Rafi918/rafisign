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
            snapshotsRow
            sourceRow
            updateRow
            if isErosionGuest {
                erosionCard
            }
        }
        .id(refreshToken)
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
                    Label("شغّل النسخة: \(clone.appInfo.remark ?? clone.appInfo.relativeBundlePath ?? "")",
                          systemImage: "play.square")
                }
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
