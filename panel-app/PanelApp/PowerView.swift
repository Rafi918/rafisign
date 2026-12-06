import SwiftUI

/// الطاقة — sleep / off / sleep-until, power-events log, thermal guard log.
struct PowerView: View {
    @EnvironmentObject var store: PanelStore

    @State private var wakeTime = Date()
    @State private var confirmSleep = false
    @State private var confirmOff = false
    @State private var confirmSleepUntil = false
    @State private var confirmAllOff = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ActionFeedbackBar(runningAction: store.runningAction, outcome: store.actionOutcome)
                    if let message = store.errorMessage {
                        infoBanner(message, color: Theme.clay, icon: "wifi.exclamationmark")
                    }

                    PanelCard(title: "إيقاف طارئ", systemImage: "exclamationmark.octagon.fill") {
                        actionButton(
                            title: "طفّي كلشي",
                            subtitle: "ينوّم الكالي — وكل الشغل يوقف وياه",
                            icon: "octagon.fill",
                            color: Theme.clay,
                            actionKey: "all_off"
                        ) { confirmAllOff = true }
                    }

                    PanelCard(title: "التحكم بالطاقة", systemImage: "power") {
                        VStack(spacing: 10) {
                            actionButton(
                                title: "نوم",
                                subtitle: "ينام هسه ويرجع بلمسة أو بموعد",
                                icon: "moon.fill",
                                color: Theme.palm,
                                actionKey: "sleep"
                            ) { confirmSleep = true }

                            actionButton(
                                title: "إيقاف",
                                subtitle: "يطفي الجهاز بالكامل",
                                icon: "power",
                                color: Theme.clay,
                                actionKey: "off"
                            ) { confirmOff = true }
                        }
                    }

                    PanelCard(title: "شاشة الكالي", systemImage: "display") {
                        // The screen's CURRENT known state, always
                        // visible beside the buttons — read straight
                        // from status.display_on, never guessed. When
                        // the agent doesn't report the field, say so.
                        HStack(spacing: 8) {
                            Circle()
                                .fill(displayStateColor)
                                .frame(width: 10, height: 10)
                            Text(displayStateText)
                                .font(.subheadline.bold())
                                .foregroundStyle(Theme.ink)
                        }
                        if let on = store.status?.displayOn {
                            // Agent reports the live monitor state: one
                            // toggle-style button that flips it. No
                            // confirmation — harmless and reversible.
                            actionButton(
                                title: on ? "إطفاء الشاشة" : "تشغيل الشاشة",
                                subtitle: on ? "دوس لإطفاء الشاشة" : "دوس لتشغيل الشاشة",
                                icon: "display",
                                color: on ? Theme.clay : Theme.palm,
                                actionKey: on ? "display_off" : "display_on"
                            ) {
                                Task {
                                    await store.perform(on ? "display_off" : "display_on")
                                    await store.refresh()
                                }
                            }
                        } else {
                            // Agent doesn't report display_on (wedged X
                            // session / older agent): two plain buttons,
                            // state line above already says it's unknown.
                            VStack(spacing: 10) {
                                actionButton(
                                    title: "إطفاء الشاشة",
                                    subtitle: "طفي شاشة الكالي",
                                    icon: "display",
                                    color: Theme.clay,
                                    actionKey: "display_off"
                                ) {
                                    Task {
                                        await store.perform("display_off")
                                        await store.refresh()
                                    }
                                }

                                actionButton(
                                    title: "تشغيل الشاشة",
                                    subtitle: "شغّل شاشة الكالي",
                                    icon: "display",
                                    color: Theme.palm,
                                    actionKey: "display_on"
                                ) {
                                    Task {
                                        await store.perform("display_on")
                                        await store.refresh()
                                    }
                                }
                            }
                        }
                    }

                    PanelCard(title: "نوم حتى ساعة", systemImage: "alarm.fill") {
                        DatePicker(
                            "يرجع يشتغل الساعة",
                            selection: $wakeTime,
                            displayedComponents: .hourAndMinute
                        )
                        .font(.subheadline)
                        Button {
                            confirmSleepUntil = true
                        } label: {
                            HStack(spacing: 8) {
                                if store.isRunning("sleepuntil") {
                                    ProgressView()
                                        .tint(Theme.ivory)
                                }
                                Text(store.isRunning("sleepuntil") ? "جارٍ التنفيذ…" : "نام حتى \(formatTime12h(wakeTime))")
                                    .font(.headline)
                                    .foregroundStyle(Theme.ivory)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.palm)
                        .disabled(store.isActionRunning)
                    }

                    if let status = store.status,
                       (status.powerbrain != nil || !status.powerbrainLogTail.isEmpty) {
                        PanelCard(title: "حارس الحرارة", systemImage: "shield.lefthalf.filled") {
                            if let line = status.powerbrain, !line.isEmpty {
                                Text(formatLogLine(line))
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.ink)
                            }
                            logList(status.powerbrainLogTail)
                        }
                    }

                    PanelCard(title: "سجل الكهرباء", systemImage: "bolt.fill") {
                        if let events = store.status?.powerEventsTail, !events.isEmpty {
                            logList(events)
                        } else {
                            Text("ماكو أحداث مسجلة بعد")
                                .font(.subheadline)
                                .foregroundStyle(Theme.softInk)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.ivory)
            .navigationTitle("الطاقة")
            .refreshable {
                await store.refresh()
            }
            .alert("تطفي كلشي؟", isPresented: $confirmAllOff) {
                Button("إلغاء", role: .cancel) {}
                Button("طفّي كلشي", role: .destructive) {
                    Task { await store.perform("all_off") }
                }
            } message: {
                Text("الكالي حينام هسه، وكل الشغل يوقف لحد ما يرجع يشتغل.")
            }
            .alert("تنام؟", isPresented: $confirmSleep) {
                Button("إلغاء", role: .cancel) {}
                Button("نام") {
                    Task { await store.perform("sleep") }
                }
            } message: {
                Text("الكالي حينام هسه. يرجع بوكزة شبكة أو بالموعد المجدول.")
            }
            .alert("تطفيه؟", isPresented: $confirmOff) {
                Button("إلغاء", role: .cancel) {}
                Button("اطفِ", role: .destructive) {
                    Task { await store.perform("off") }
                }
            } message: {
                Text("الكالي حيطفى بالكامل. ما يرجع إلا بزر التشغيل أو وكزة شبكة إذا مفعّلة.")
            }
            .alert("نوم حتى \(formatTime12h(wakeTime))؟", isPresented: $confirmSleepUntil) {
                Button("إلغاء", role: .cancel) {}
                Button("نام") {
                    Task { await store.perform("sleepuntil", arg: apiTimeString(wakeTime)) }
                }
            } message: {
                Text("الكالي حينام هسه ويرجع يشتغل الساعة \(formatTime12h(wakeTime)).")
            }
        }
    }

    /// The screen state line for the «شاشة الكالي» card — a direct
    /// read of status.display_on. Absent field = honestly unknown.
    private var displayStateText: String {
        switch store.status?.displayOn {
        case .some(true): return "الشاشة: مشتغلة"
        case .some(false): return "الشاشة: مطفية"
        case .none: return "حالة الشاشة: غير معروفة هسه"
        }
    }

    private var displayStateColor: Color {
        switch store.status?.displayOn {
        case .some(true): return Theme.palm
        case .some(false): return Theme.clay
        case .none: return Theme.softInk
        }
    }

    /// 24-hour HH:MM — the panel-agent API contract for the
    /// sleepuntil arg. Never show this to the user; displays use
    /// formatTime12h (12-hour with ص/م).
    private func apiTimeString(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private func infoBanner(_ message: String, color: Color, icon: String) -> some View {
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

    /// One big tappable action row. When the store action named by
    /// `actionKey` is in flight, the row itself shows it — subtitle
    /// becomes «جارٍ التنفيذ…» and the chevron becomes a spinner —
    /// and every action row disables while any action runs, so a
    /// press can never double-fire or look ignored.
    private func actionButton(title: String, subtitle: String, icon: String, color: Color, actionKey: String? = nil, action: @escaping () -> Void) -> some View {
        let isRunning = actionKey.map { store.isRunning($0) } ?? false
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Theme.ivory)
                    .frame(width: 42, height: 42)
                    .background(color)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.ink)
                    Text(isRunning ? "جارٍ التنفيذ…" : subtitle)
                        .font(.caption)
                        .foregroundStyle(isRunning ? Theme.palm : Theme.softInk)
                }
                Spacer()
                if isRunning {
                    ProgressView()
                        .tint(Theme.palm)
                } else {
                    Image(systemName: "chevron.left")
                        .font(.caption.bold())
                        .foregroundStyle(Theme.softInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Theme.ivory)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(store.isActionRunning)
        .opacity(store.isActionRunning && !isRunning ? 0.55 : 1)
    }

    private func logList(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(formatLogLine(line))
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.softInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
        }
    }
}
