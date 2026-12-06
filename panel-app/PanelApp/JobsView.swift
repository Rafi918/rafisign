import SwiftUI

/// الوظائف — read-only job states from /status, plus the printer
/// section (state + test page) and the bots section (v1.1).
struct JobsView: View {
    @EnvironmentObject var store: PanelStore

    @State private var confirmTestPrint = false
    @State private var reprintTarget: PrintArchiveItem?

    private var reprintConfirmBinding: Binding<Bool> {
        Binding(
            get: { reprintTarget != nil },
            set: { if !$0 { reprintTarget = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ActionFeedbackBar(runningAction: store.runningAction, outcome: store.actionOutcome)

                    if let message = store.errorMessage {
                        HStack(spacing: 10) {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(Theme.clay)
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(Theme.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Theme.clay.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if let printer = store.status?.printer {
                        printerCard(printer)
                    }

                    if let archive = store.status?.printArchive, !archive.isEmpty {
                        archiveCard(archive)
                    }

                    if let jobs = store.status?.jobs {
                        jobRow(
                            name: "حاجب الإعلانات",
                            detail: "يصد إعلانات البيت كله من الراوتر",
                            icon: "shield.fill",
                            state: jobs.homeAdblock
                        )
                        jobRow(
                            name: "مصنع الطباعة",
                            detail: "يجهّز أوراق الأسئلة الصبح ويطبعها",
                            icon: "printer.fill",
                            state: jobs.morningPrint
                        )
                        jobRow(
                            name: "إصلاح القنوات",
                            detail: "يراقب قائمة قنوات التلفزيون ويصلحها وحده",
                            icon: "tv.fill",
                            state: jobs.channelHeal
                        )
                    } else if store.isLoading {
                        ProgressView("جاري الاتصال بالكالي…")
                            .padding(.top, 40)
                    } else {
                        Text("ماكو بيانات وظائف بعد — اسحب للأسفل للتحديث")
                            .font(.subheadline)
                            .foregroundStyle(Theme.softInk)
                            .padding(.top, 40)
                    }

                    if let bots = store.status?.bots, !bots.isEmpty {
                        botsCard(bots)
                    }
                }
                .padding(16)
            }
            .background(Theme.ivory)
            .navigationTitle("الوظائف")
            .refreshable {
                await store.refresh()
            }
            .alert("تطبع صفحة اختبار؟", isPresented: $confirmTestPrint) {
                Button("إلغاء", role: .cancel) {}
                Button("اطبع") {
                    Task {
                        await store.perform("test_print")
                        await store.refresh()
                    }
                }
            } message: {
                Text("الطابعة راح تطبع صفحة وحدة مكتوب عليها إنها اختبار.")
            }
            .alert("إعادة طباعة", isPresented: reprintConfirmBinding) {
                Button("إلغاء", role: .cancel) {
                    reprintTarget = nil
                }
                Button("اطبع") {
                    if let item = reprintTarget {
                        Task {
                            await store.perform("reprint", arg: item.id)
                            await store.refresh()
                        }
                    }
                    reprintTarget = nil
                }
            } message: {
                Text("تطبع \(reprintTarget?.name ?? "الملف") من جديد؟")
            }
        }
    }

    // MARK: - Printer (v1.1)

    private func printerCard(_ printer: PrinterStatus) -> some View {
        PanelCard(title: "الطابعة", systemImage: "printer.fill") {
            HStack(spacing: 8) {
                Circle()
                    .fill((printer.online ?? false) ? Theme.palm : Theme.clay)
                    .frame(width: 10, height: 10)
                Text((printer.online ?? false) ? "متصلة وجاهزة" : "ما تبين على الشبكة هسه")
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.ink)
            }
            HStack(alignment: .bottom, spacing: 24) {
                StatBlock(value: "\(printer.printedToday ?? 0)", label: "انطبع اليوم")
                StatBlock(value: "\(printer.queueJobs ?? 0)", label: "شغل بالانتظار")
            }
            if let supplies = printer.supplies {
                suppliesBlock(supplies)
            }
            Button {
                confirmTestPrint = true
            } label: {
                HStack(spacing: 8) {
                    if store.isRunning("test_print") {
                        ProgressView()
                            .tint(Theme.ivory)
                    }
                    Text(store.isRunning("test_print") ? "جارٍ التنفيذ…" : "صفحة اختبار")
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
    }

    // MARK: - Printer supplies (v1.2)

    private func suppliesBlock(_ supplies: PrinterSupplies) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let ink = supplies.ink, !ink.isEmpty {
                Text("الحبر")
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.ink)
                ForEach(Array(ink.enumerated()), id: \.offset) { _, item in
                    inkRow(item)
                }
            }
            switch (supplies.paper ?? "").lowercased() {
            case "empty":
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("الورق خالص")
                        .font(.subheadline.bold())
                }
                .foregroundStyle(.red)
            case "ok":
                Text("الورق موجود")
                    .font(.caption)
                    .foregroundStyle(Theme.softInk)
            default:
                EmptyView()
            }
        }
    }

    private func inkRow(_ ink: InkLevel) -> some View {
        let level = ink.clampedLevel
        return HStack(spacing: 10) {
            Text(ink.displayName)
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
                .frame(width: 52, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Theme.softInk.opacity(0.18))
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(level < 20 ? Theme.clay : Theme.palm)
                        .frame(width: geo.size.width * CGFloat(level) / 100)
                }
            }
            .frame(height: 10)
            Text("\(level)٪")
                .font(.caption.bold())
                .foregroundStyle(Theme.ink)
                .frame(width: 40)
        }
    }

    // MARK: - Print archive (v1.2)

    private func archiveCard(_ items: [PrintArchiveItem]) -> some View {
        PanelCard(title: "أرشيف المطبوعات", systemImage: "archivebox.fill") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "ملف")
                                .font(.subheadline.bold())
                                .foregroundStyle(Theme.ink)
                            HStack(spacing: 6) {
                                if let date = item.date {
                                    Text(formatServerTimestamp(date))
                                }
                                if let pages = item.pages {
                                    Text("· \(pages) صفحة")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(Theme.softInk)
                        }
                        Spacer()
                        if store.isRunning("reprint", arg: item.id) {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .tint(Theme.palm)
                                Text("جارٍ التنفيذ…")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.palm)
                            }
                        } else {
                            Button("إعادة طباعة") {
                                reprintTarget = item
                            }
                            .font(.subheadline.bold())
                            .buttonStyle(.bordered)
                            .tint(Theme.palm)
                            .disabled(store.isActionRunning)
                        }
                    }
                    if item.id != items.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    // MARK: - Bots (v1.1)

    private func botsCard(_ bots: [BotStatus]) -> some View {
        PanelCard(title: "البوتات", systemImage: "bubble.left.and.bubble.right.fill") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(bots) { bot in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(bot.isRunning ? Theme.palm : Theme.softInk)
                            .frame(width: 9, height: 9)
                        Text(bot.name ?? "بوت")
                            .font(.subheadline.bold())
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text(bot.label)
                            .font(.subheadline)
                            .foregroundStyle(bot.isRunning ? Theme.palm : Theme.softInk)
                    }
                }
            }
        }
    }

    private func jobRow(name: String, detail: String, icon: String, state: JobState?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.ivory)
                .frame(width: 44, height: 44)
                .background(state?.isActive == true ? Theme.palm : Theme.softInk)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.softInk)
            }
            Spacer()
            Text(state?.label ?? "—")
                .font(.subheadline.bold())
                .foregroundStyle(state?.isActive == true ? Theme.palm : Theme.clay)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 6, x: 0, y: 2)
    }
}
