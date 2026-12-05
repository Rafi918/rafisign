import SwiftUI

/// الرئيسية — device state, temperature, battery, AC, uptime, cuts today.
struct HomeView: View {
    @EnvironmentObject var store: PanelStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let message = store.errorMessage {
                        errorBanner(message)
                    }
                    if let days = CertInfo.daysRemaining, days <= 2 {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(days < 0
                                 ? "شهادة اللوحة انتهت — جدّدها من المحرك"
                                 : "تنبيه: شهادة اللوحة باقي لها \(days) يوم بس — جدّدها من المحرك قبل ما تخلص")
                                .font(.subheadline.bold())
                                .foregroundStyle(Theme.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.orange.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if let status = store.status {
                        statusCards(status)
                    } else if store.isLoading {
                        ProgressView("جاري الاتصال بالكالي…")
                            .padding(.top, 40)
                    } else if store.errorMessage == nil {
                        Text("اسحب للأسفل حتى نحدّث الحالة")
                            .foregroundStyle(Theme.softInk)
                            .padding(.top, 40)
                    }
                    if let updated = store.lastUpdated {
                        Text("آخر تحديث: \(formatTime12h(updated))")
                            .font(.caption)
                            .foregroundStyle(Theme.softInk)
                    }
                    Text("لوحة رافي — RAFI")
                        .font(.caption2)
                        .foregroundStyle(Theme.softInk)
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .background(Theme.ivory)
            .navigationTitle("لوحة رافي")
            .refreshable {
                await store.refresh()
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(Theme.clay)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
            Spacer()
            Button("حاول مرة ثانية") {
                Task { await store.refresh() }
            }
            .font(.subheadline.bold())
            .foregroundStyle(Theme.palm)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.clay.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func statusCards(_ status: PanelStatus) -> some View {
        // Device + state
        PanelCard(title: status.device ?? "الكالي", systemImage: "laptopcomputer") {
            HStack(spacing: 8) {
                Circle()
                    .fill(stateColor(status.state))
                    .frame(width: 10, height: 10)
                Text(stateLabel(status.state))
                    .font(.title3.bold())
                    .foregroundStyle(Theme.ink)
            }
            if let load = status.load, !load.values.isEmpty {
                Text("الحمل: \(load.shortText)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.softInk)
            }
            if let uptime = status.uptimeSeconds {
                Text("مشتغل من: \(formatUptime(uptime))")
                    .font(.subheadline)
                    .foregroundStyle(Theme.softInk)
            }
        }

        // Temperature
        PanelCard(title: "الحرارة", systemImage: "thermometer.medium") {
            if let temp = status.tempMaxC {
                StatBlock(
                    value: "\(Int(temp.rounded()))°",
                    label: "أعلى حرارة بالمعالج",
                    tint: temp >= 82 ? Theme.clay : Theme.ink
                )
            } else {
                Text("ماكو قراءة حرارة")
                    .foregroundStyle(Theme.softInk)
            }
            if let sources = status.tempSourcesC, !sources.isEmpty {
                // temp_sources_c is a bare array of sensor readings (no names).
                ForEach(Array(sources.enumerated()), id: \.offset) { index, value in
                    HStack {
                        Text("حسّاس \(index + 1)")
                            .font(.caption)
                            .foregroundStyle(Theme.softInk)
                        Spacer()
                        Text("\(Int(value.rounded()))°")
                            .font(.caption.bold())
                            .foregroundStyle(Theme.ink)
                    }
                }
            }
        }

        // Battery + AC
        PanelCard(title: "البطارية والكهرباء", systemImage: "battery.75percent") {
            if let battery = status.battery {
                HStack(alignment: .bottom, spacing: 24) {
                    if let percent = battery.percent {
                        StatBlock(value: "\(Int(percent.rounded()))٪", label: "شحن البطارية")
                    }
                    if let health = battery.healthPercent {
                        StatBlock(value: "\(Int(health.rounded()))٪", label: "صحة البطارية")
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: (battery.acOnline ?? false) ? "powerplug.fill" : "powerplug")
                        .foregroundStyle((battery.acOnline ?? false) ? Theme.palm : Theme.clay)
                    Text((battery.acOnline ?? false) ? "الكهرباء واصلة" : "الكهرباء مقطوعة — يشتغل على البطارية")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
                if let chargeState = battery.status, !chargeState.isEmpty {
                    Text("حالة الشحن: \(chargeState)")
                        .font(.caption)
                        .foregroundStyle(Theme.softInk)
                }
            } else {
                Text("ماكو قراءة بطارية")
                    .foregroundStyle(Theme.softInk)
            }
        }

        // Power cuts today
        PanelCard(title: "كهرباء بغداد", systemImage: "bolt.slash.fill") {
            StatBlock(
                value: "\(status.powerCutsToday)",
                label: "مرة انقطعت الكهرباء اليوم",
                tint: status.powerCutsToday > 0 ? Theme.clay : Theme.ink
            )
        }

        // TV channel self-heal (v1.2)
        if let tv = status.tv {
            PanelCard(title: "التلفزيون", systemImage: "tv.fill") {
                if let lastHeal = tv.lastHeal {
                    Text("آخر إصلاح للقنوات: \(formatServerTimestamp(lastHeal))")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
                if let alive = tv.alive, let total = tv.total {
                    StatBlock(value: "\(alive) من \(total)", label: "قناة حية")
                }
                HStack(spacing: 8) {
                    Image(systemName: (tv.pushed ?? false) ? "checkmark.circle.fill" : "clock.fill")
                        .foregroundStyle((tv.pushed ?? false) ? Theme.palm : Theme.clay)
                    Text((tv.pushed ?? false) ? "القائمة وصلت للتلفزيون" : "القائمة تنتظر تشغيل التلفزيون")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
            }
        }
    }

    private func stateLabel(_ state: String?) -> String {
        switch (state ?? "").lowercased() {
        case "on", "online", "up", "running", "active": return "مشتغل"
        case "off", "offline", "down": return "مطفي"
        case "sleep", "sleeping", "suspended": return "نايم"
        case "": return "مشتغل"
        default: return state ?? "مشتغل"
        }
    }

    private func stateColor(_ state: String?) -> Color {
        switch (state ?? "").lowercased() {
        case "off", "offline", "down": return Theme.clay
        case "sleep", "sleeping", "suspended": return .orange
        default: return Theme.palm
        }
    }
}
