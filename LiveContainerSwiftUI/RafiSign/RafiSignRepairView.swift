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

struct RafiSignRepairView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var report: RafiSignHealthReport?
    @State private var diagnosticText: String = ""
    @State private var refreshing = false
    @State private var sharingDiagnostic = false

    private var apps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }

    var body: some View {
        List {
            statusSection
            handoverSection
            guardSection
            failureSection
            serverSection
            compatSuggestionSection
            multitaskSection
            updatesSection
            exportSection
        }
        .navigationTitle("إصلاح")
        .onAppear {
            report = RafiSignHealth.evaluate(apps: apps)
            diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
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
            }
            Button {
                refreshing = true
                Task {
                    await RafiSignHealth.attemptRefresh(source: "repair-screen", budgeted: false)
                    report = RafiSignHealth.evaluate(apps: apps)
                    diagnosticText = RafiSignDiagnostic.buildText(apps: apps)
                    refreshing = false
                }
            } label: {
                Label("جدّد هسه", systemImage: "arrow.clockwise")
            }
            .disabled(refreshing)
        }
    }

    // MARK: Handover state

    private var handoverSection: some View {
        Section(header: Text("تسجيل الدخول")) {
            switch report?.handoverState ?? "none" {
            case "imported":
                Label("انزرع دخولك من التثبيت — ما تحتاج تسجّل مرة ثانية", systemImage: "checkmark.circle.fill")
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
            Text(RafiSignMultitaskCaps.dockHeaderText).font(.subheadline)
            Stepper("حد التعدد: \(RafiSignMultitaskCaps.effectiveCap)",
                    value: Binding(
                        get: { RafiSignMultitaskCaps.userOverride ?? RafiSignMultitaskCaps.effectiveCap },
                        set: { RafiSignMultitaskCaps.userOverride = $0 }
                    ), in: 0...4)
            Text("الحد التلقائي لجهازك: \(RafiSignMultitaskCaps.tierCap) (الطبقة \(RafiSignMultitaskCaps.tier.rawValue))")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: F2 offers

    private var updatesSection: some View {
        Section(header: Text("تحديثات التطبيقات")) {
            let offers = RafiSignUpdates.storedOffers()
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
                Task { _ = await RafiSignUpdates.checkForOffers(apps: apps) }
            }
        }
    }

    // MARK: Export (M7)

    private var exportSection: some View {
        Section(header: Text("تقرير التشخيص")) {
            Text("التقرير بيه حالة الجهاز والإعدادات بس — ما بيه حسابك ولا كلمات السر ولا أي بيانات من تطبيقاتك")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                sharingDiagnostic = true
            } label: {
                Label("إرسال تقرير لرافي", systemImage: "paperplane")
            }
            .sheet(isPresented: $sharingDiagnostic) {
                ActivityViewController(activityItems: [diagnosticText])
            }
        }
    }
}
