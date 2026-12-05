import SwiftUI

/// الوظائف — read-only job states from /status, plus the printer
/// section (state + test page) and the bots section (v1.1).
struct JobsView: View {
    @EnvironmentObject var store: PanelStore

    @State private var confirmTestPrint = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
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
                            name: "السينما",
                            detail: "تنزيلات الليل ومكتبة أفلام للتلفزيون",
                            icon: "film.fill",
                            state: jobs.cinema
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
            Button {
                confirmTestPrint = true
            } label: {
                Text("صفحة اختبار")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.palm)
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
                .foregroundStyle(.white)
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
