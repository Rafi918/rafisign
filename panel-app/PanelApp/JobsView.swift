import SwiftUI

/// الوظائف — read-only job states from /status.
struct JobsView: View {
    @EnvironmentObject var store: PanelStore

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
                }
                .padding(16)
            }
            .background(Theme.ivory)
            .navigationTitle("الوظائف")
            .refreshable {
                await store.refresh()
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
