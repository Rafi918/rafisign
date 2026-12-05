import SwiftUI

/// الشبكة — v1.1: internet speed check, ad-block counters for today,
/// and who is on the home Wi-Fi (from Kali's ARP table + leases).
/// Read-only except the speed check, which is light by design: the
/// agent downloads at most ~2 MB and never saturates the link.
struct NetworkView: View {
    @EnvironmentObject var store: PanelStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let message = store.actionMessage {
                        banner(message, color: Theme.palm, icon: "checkmark.circle.fill")
                    }
                    if let message = store.errorMessage {
                        banner(message, color: Theme.clay, icon: "wifi.exclamationmark")
                    }

                    speedCard

                    if let adblock = store.status?.adblock {
                        PanelCard(title: "حاجب الإعلانات", systemImage: "shield.fill") {
                            HStack(alignment: .bottom, spacing: 24) {
                                StatBlock(
                                    value: "\(adblock.blockedToday ?? 0)",
                                    label: "إعلان انصد اليوم",
                                    tint: Theme.palm
                                )
                                StatBlock(
                                    value: "\(adblock.queriesToday ?? 0)",
                                    label: "استعلام اليوم"
                                )
                            }
                        }
                    }

                    devicesCard
                }
                .padding(16)
            }
            .background(Theme.ivory)
            .navigationTitle("الشبكة")
            .refreshable {
                await store.refresh()
            }
        }
    }

    // MARK: - Speed

    private var speedCard: some View {
        PanelCard(title: "سرعة النت", systemImage: "speedometer") {
            if let speed = store.status?.speed,
               (speed.downMbps != nil || speed.pingMs != nil) {
                HStack(alignment: .bottom, spacing: 24) {
                    if let down = speed.downMbps {
                        StatBlock(
                            value: String(format: "%.1f", down),
                            label: "ميغابت/ثانية — تنزيل"
                        )
                    }
                    if let ping = speed.pingMs {
                        StatBlock(
                            value: String(format: "%.0f", ping),
                            label: "مللي ثانية — الاستجابة"
                        )
                    }
                }
                if let at = speed.at {
                    Text("آخر فحص: \(formatTime12h(Date(timeIntervalSince1970: at)))")
                        .font(.caption)
                        .foregroundStyle(Theme.softInk)
                }
            } else {
                Text("ما انفحصت السرعة بعد")
                    .font(.subheadline)
                    .foregroundStyle(Theme.softInk)
            }
            Button {
                Task {
                    await store.perform("speed_test")
                    // The agent runs the check in the background
                    // (a few seconds); poll twice so the result
                    // lands on screen without waiting for the
                    // 30 s auto-refresh.
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    await store.refresh()
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    await store.refresh()
                }
            } label: {
                Text("افحص السرعة")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.palm)
        }
    }

    // MARK: - Devices

    private var devicesCard: some View {
        PanelCard(title: "منو على الشبكة", systemImage: "wifi") {
            if let devices = store.status?.wifiDevices, !devices.isEmpty {
                Text("\(devices.count) جهاز مبين على شبكة البيت")
                    .font(.subheadline)
                    .foregroundStyle(Theme.softInk)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(devices) { device in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone")
                                .foregroundStyle(Theme.palm)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.displayName)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.ink)
                                Text(deviceDetail(device))
                                    .font(.caption)
                                    .foregroundStyle(Theme.softInk)
                            }
                            Spacer()
                            if let seen = device.lastSeen {
                                Text(formatTime12h(Date(timeIntervalSince1970: seen)))
                                    .font(.caption)
                                    .foregroundStyle(Theme.softInk)
                            }
                        }
                    }
                }
            } else if store.isLoading {
                ProgressView("جاري الاتصال بالكالي…")
            } else {
                Text("ماكو أجهزة مبينة هسه")
                    .font(.subheadline)
                    .foregroundStyle(Theme.softInk)
            }
        }
    }

    private func deviceDetail(_ device: WifiDevice) -> String {
        var parts: [String] = []
        if let ip = device.ip { parts.append(ip) }
        if let mac = device.mac { parts.append(mac) }
        return parts.joined(separator: "  ·  ")
    }

    private func banner(_ message: String, color: Color, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(color.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
