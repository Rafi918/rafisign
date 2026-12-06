//
//  RafiSignAllSetView.swift
//  RafiSign 2.6.0 (Zeus take ⑥) — the «جاهز — كل شي بمكانه» card.
//
//  Zeus ends its setup with a "You're All Set" screen: version +
//  expiry, pairing ✓, Developer Mode ✓, and the one manual step
//  left, all in one place. RafiSign's facts existed but were
//  scattered across the repair screen's sections; this view is
//  the one-place summary, rendered ONLY from readers that already
//  exist (health evaluation, pairing record state, handover
//  state, the readiness stamp) — it computes nothing of its own.
//
//  Honesty rules, load-bearing:
//  - Two rows are USER-CONFIRMED, not detected: iOS gives no API
//    for Developer Mode state or for Shortcuts automation state,
//    so the app must not print a ✓ it cannot have read. (Zeus can
//    print "Developer Mode On" only because its installer asked
//    the user to turn it on.) The rows say who confirmed them.
//  - Nothing here claims a renewal is "set forever": the cert row
//    shows the same read-back expiry every other surface shows.
//

import SwiftUI

struct RafiSignAllSetView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var report: RafiSignHealthReport?
    @AppStorage("RafiSignAllSetAutomationConfirmed") private var automationConfirmed = false
    @AppStorage("RafiSignAllSetDevModeConfirmed") private var devModeConfirmed = false

    private var apps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }

    var body: some View {
        List {
            Section {
                Label("جاهز — كل شي بمكانه", systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("هاي البطاقة تجمع حالتك من نفس القراءات اللي تستخدمها شاشة الإصلاح — ما بيها رقم من برّه هاي القراءات")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section(header: Text("الحالة المقروءة من الجهاز")) {
                row("نسخة رافي ساين", RafiSignSelfUpdate.currentVersion, ok: true)
                if let report, let expiry = report.expiry, let days = report.daysRemaining {
                    row("الشهادة", "تنتهي \(expiry.formatted(date: .abbreviated, time: .omitted)) — باقي \(String(format: "%.1f", days)) يوم", ok: days > 1)
                } else {
                    row("الشهادة", "ما انقرأت من الملف الشخصي", ok: false)
                }
                pairingRow
                handoverRow
                readinessRow
            }

            Section(header: Text("خطوات انت تأكدها")) {
                Toggle("بنَيت أتمتة التجديد (عند الشحن أو ٣:٣٠)", isOn: $automationConfirmed)
                Toggle("وضع المطوّر مفعّل", isOn: $devModeConfirmed)
                Text("النظام ما يسمح لأي تطبيق يقرأ هذني من برّه — تأكيدك انت هو الدليل، والبطاقة ما تدّعي غيره")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("بطاقة الجاهزية")
        .onAppear { report = RafiSignHealth.evaluate(apps: apps) }
        .onReceive(NotificationCenter.default.publisher(for: .rafiSignHealthDidChange)) { _ in
            report = RafiSignHealth.evaluate(apps: apps)
        }
    }

    private func row(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack(alignment: .top) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.body)
            }
        }
    }

    private var pairingRow: some View {
        Group {
            switch RafiSignPairing.recordState() {
            case .remoteRP(let ageDays):
                row("الاقتران", "موجود (عمر السجل \(ageDays) يوم)", ok: true)
            case .lockdownOnly:
                row("الاقتران", "موجود بس بنكهة قديمة — على نظامك تحتاج النكهة الحديثة، شوف بطاقة الاقتران بشاشة الإصلاح", ok: false)
            case .missing:
                row("الاقتران", "مفقود — التجديد يحتاجه، شوف بطاقة الاقتران بشاشة الإصلاح", ok: false)
            case .unreadable:
                row("الاقتران", "موجود بس ما ينقرأ — شوف بطاقة الاقتران بشاشة الإصلاح", ok: false)
            }
        }
    }

    private var handoverRow: some View {
        Group {
            switch report?.handoverState ?? "none" {
            case "imported":
                row("تسجيل الدخول", "انزرع من التثبيت — ما تحتاج تسجّل مرة ثانية", ok: true)
            case "session-live":
                row("تسجيل الدخول", "دخولك شغّال", ok: true)
            case "pending":
                row("تسجيل الدخول", "بذرة الدخول موجودة — افتح SideStore مرة حتى تنزرع", ok: false)
            case let state where state.hasPrefix("failed:"):
                row("تسجيل الدخول", "زرع الدخول ما اكتمل — افتح SideStore وسجّل مرة وحدة من هناك", ok: false)
            default:
                row("تسجيل الدخول", "يتم من SideStore المدمج، مرة وحدة بس", ok: false)
            }
        }
    }

    private var readinessRow: some View {
        Group {
            if let stamp = UserDefaults.standard.dictionary(forKey: RafiSignHealth.readinessStampKey),
               let at = stamp["at"] as? Double {
                let passed = stamp["passed"] as? Bool ?? false
                let when = Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened)
                row("فحص الجاهزية", passed ? "انجح بتاريخ \(when)" : "آخر فحص (\(when)) ما اكتمل — شغّله من شاشة البداية", ok: passed)
            } else {
                row("فحص الجاهزية", "بعد ما انفَحص — شغّله من آخر شاشة البداية", ok: false)
            }
        }
    }
}
