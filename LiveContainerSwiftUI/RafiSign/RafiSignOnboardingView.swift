//
//  RafiSignOnboardingView.swift
//  RafiSign batch 1 — refresh-hardening H6: the guided setup.
//
//  One action per card, plain Arabic, ~2 minutes. The app never claims
//  to have done a step only the student can do (VPN consent, system
//  toggles, shortcut automations) — the cards guide, the student taps,
//  and the flow ends with the V2-4 readiness proof, not a promise:
//  green means «جاهز هسه», never «جاهز دائماً».
//
//  The iOS-27 warning card (refresh-hardening §4, verbatim) is shown
//  BEFORE G2 sign-in on 27.x lines and must be acknowledged.
//

import SwiftUI

struct RafiSignOnboardingView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var acknowledged27 = false
    @State private var doneSteps: Set<String> = []
    @State private var proof: RafiSignHealth.ReadinessResult?
    @State private var runningProof = false

    static let completedKey = "RafiSignOnboardingCompleted.v1"

    private var apps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }
    private var line: RafiSignIOSLine { RafiSignIOSLine.current }

    var body: some View {
        List {
            Section {
                Text("إعداد RafiSign — خطوة وحدة بكل بطاقة")
                    .font(.headline)
            }

            if line == .warning27 && !acknowledged27 {
                Section(header: Text("قبل ما نبدي")) {
                    Text(RafiSignWordings.ios27Warning)
                    Button("فهمت — كمّل") { acknowledged27 = true }
                        .font(.headline)
                }
            } else {
                stepsSection
                proofSection
            }
        }
        .navigationTitle("البداية")
    }

    private func step(_ id: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top) {
            Button {
                if doneSteps.contains(id) { doneSteps.remove(id) } else { doneSteps.insert(id) }
            } label: {
                Image(systemName: doneSteps.contains(id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(doneSteps.contains(id) ? .green : .secondary)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var stepsSection: some View {
        Group {
            step("G1", "ثبّت LocalDevVPN من متجر التطبيقات وافتحه",
                 "افتحه وفعّل الاتصال ووافق على إذن الـVPN — هاي الموافقة بس انت تكدر تنطيها")
            step("G2", "سجّل دخولك بحساب Apple مالتك",
                 "من SideStore المدمج: دخول مرة وحدة بحسابك العادي — ما تحتاج حساب ثاني أبداً")
            step("G3", "فعّل الإشعارات",
                 "من يطلب التطبيق الإذن، اضغط «سماح» — التنبيهات توصلك قبل ما تخلص الشهادة")
            step("G4", "فعّل تحديث التطبيقات بالخلفية",
                 "الإعدادات ← عام ← تحديث التطبيقات بالخلفية: شغّله، وتأكد RafiSign مشتغل بالقائمة")
            step("G5", "أضف اختصار التجديد",
                 "من رابط الاختصار: اضغط «إضافة اختصار» — أو ابنِ الخطوات السبع من البطاقة المطبوعة")
            step("G6", "شغّل الاختصار مرة وحدة بإيدك",
                 "شغّل «تجديد رافي ساين» ووافق على أي طلب يطلع — حتى تشتغل الأتمتة بعدين بدون ما تسألك")
            step("G7", "سوِّ الأتمتة الأولى: كل يوم ٣:٣٠",
                 "الاختصارات ← أتمتة ← + ← وقت من اليوم ← يومياً ← ٣:٣٠ ← تشغيل فوراً ← اختر «تجديد رافي ساين» ← تم")
            step("G8", "سوِّ الأتمتة الثانية: عند الشحن",
                 "الاختصارات ← أتمتة ← + ← الشاحن ← تم التوصيل ← تشغيل فوراً ← اختر «تجديد رافي ساين» ← تم")
            if line != .supported || ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 16 {
                step("G9", "وضع المطور",
                     "الإعدادات ← الخصوصية والأمان ← وضع المطوّر: شغّله، أعد التشغيل، ووافق")
            }
            if line == .supported18 {
                Section {
                    Text("على نظامك: جدّد بإيدك مرة بالأسبوع زيادة على الأتمتة — افتح RafiSign واضغط «جدّد هسه» من شاشة الإصلاح")
                        .font(.subheadline)
                }
            }
            if line == .warning27 {
                Section {
                    Text(RafiSignWordings.ios27WeeklyReminder)
                        .font(.subheadline)
                }
            }
            if line == .pastBoundary {
                Section {
                    Text(RafiSignWordings.w6PastBoundary)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var proofSection: some View {
        Section(header: Text("فحص الجاهزية")) {
            Text("الفحص يجرب تجديداً حقيقياً جدامك — مو وعد")
                .font(.subheadline).foregroundStyle(.secondary)
            Button {
                runningProof = true
                Task {
                    proof = await RafiSignHealth.runReadinessProof(apps: apps)
                    if proof?.passed == true {
                        UserDefaults.standard.set(true, forKey: Self.completedKey)
                    }
                    runningProof = false
                }
            } label: {
                Label("افحص هسه", systemImage: "checkmark.shield")
            }
            .disabled(runningProof)

            if let proof {
                ForEach(proof.lines, id: \.self) { line in
                    Text(line).font(.subheadline)
                }
                if proof.passed {
                    Label("جاهز هسه — التجديد انفحص واشتغل جدامك", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.headline)
                } else {
                    Label("بعد أكو خطوة ناقصة — راجع البطاقات فوك", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}
