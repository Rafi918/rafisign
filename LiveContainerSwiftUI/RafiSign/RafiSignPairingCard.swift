//
//  RafiSignPairingCard.swift
//  RafiSign 2.5.0 (Wave E) — the repair screen's pairing card
//  (version-tiered-pairing-design.md §3): one card, three tier
//  bodies, rendered by the detected tier — never by a choice (§4).
//
//  Tier A (iOS 27+): pairing health, and — once the Phase-1 spike
//  has configured a responder bridge — the §3.1 in-app attempt
//  (advertise → Settings → PIN → record lands → «تم الإصلاح»).
//  Until then the card leads with the proven engine route, the
//  design's own fallback #1, and says so. Tier B: the honest
//  one-time computer file, with the 26.4 wrong-flavour trap named
//  on sight. Tier C: the honest routing message, nothing more.
//  Developer Mode is the prerequisite on every tier (§3.0); its
//  guided steps appear whenever no record exists.
//
//  Style rules honoured: plain Arabic, one action per step, and
//  every English system label alone on its own line, quoted as the
//  platform renders it. (The Settings labels are the design's
//  ⟦verify⟧ items — English source strings pending the Phase-1
//  screenshot pass on the reference device.)
//

import SwiftUI

struct RafiSignPairingCard: View {
    @StateObject private var attempt = RafiSignPairingAttempt()
    @State private var state: RafiSignPairing.RecordState = RafiSignPairing.recordState()

    private var tier: RafiSignPairingTier { RafiSignPairingTier.current }

    var body: some View {
        Section(header: Text("الاقتران")) {
            healthRow
            switch tier {
            case .a: tierABody
            case .b: tierBBody
            case .c: tierCBody
            }
            if case .missing = state {
                devModeGuidance
            }
        }
        .onAppear {
            state = RafiSignPairing.recordState()
            RafiSignPairing.noteTierIfChanged()
            noteCodesOnSight()
            // RafiSign 2.5.1 (W7) hook J5: the first time this
            // card renders a non-OK pairing state, the «شنو يعني
            // اقتران؟» card is offered (hosted by the repair
            // screen's overlay). One-time; an OK state offers
            // nothing.
            if case .remoteRP = state {
                // pairing is healthy — nothing to explain
            } else {
                RafiSignJITPresenter.shared.offer(.j5Pairing)
            }
        }
    }

    // MARK: Health (all tiers)

    private var healthRow: some View {
        Group {
            switch state {
            case .remoteRP(let ageDays):
                Label("ملف الاقتران موجود (عمره \(ageDays) يوم)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .lockdownOnly:
                Label("ملف الاقتران من النوع القديم", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            case .unreadable:
                Label("ملف الاقتران ما ينقرأ", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            case .missing:
                Label("ما كو ملف اقتران", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Codes are recorded when the card SEES their condition — once
    /// per sighting, not per render: the wrong-flavour trap (§1)
    /// and the unsupported tier (§1, Tier C).
    private func noteCodesOnSight() {
        if tier == .c, RafiSignPairing.lastCode?.code != RafiSignPairingCode.tierUnsupported {
            RafiSignPairing.recordCode(RafiSignPairingCode.tierUnsupported, outcome: "info",
                                       detail: "tier C device shown the honest routing card")
        }
        if case .lockdownOnly = state {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            if (v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 4)),
               RafiSignPairing.lastCode?.code != RafiSignPairingCode.wrongFlavour {
                _ = RafiSignPairing.detectWrongFlavour()
            }
        }
    }

    // MARK: Tier A

    @ViewBuilder
    private var tierABody: some View {
        if RafiSignPairing.bridgeConfigured {
            tierAAttemptFlow
        } else {
            // Pre-spike posture (design §2.3/§6): the in-app mint is
            // NOT faked. The proven repair is the engine route —
            // re-running RafiBoot pairs fresh in the same session
            // (the standing rule) — and the card says exactly that.
            Text("إصلاح الاقتران من داخل التطبيق لسا ما تفعّل على جهازك")
                .font(.subheadline)
            Text("الإصلاح المضمون هسه: افتح a-Shell وشغّل سطر تثبيت رافي بوت من جديد — الاقتران يتصلح بنفس الجلسة، وبعدها كلشي يرجع يشتغل من الجهاز")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var tierAAttemptFlow: some View {
        switch attempt.state {
        case .idle:
            Button {
                _ = attempt.start()
                state = RafiSignPairing.recordState()
            } label: {
                Label("إصلاح الاقتران من الجهاز", systemImage: "link.badge.plus")
            }
        case .advertising(let pin, _):
            Text("خلي هاي الشاشة مفتوحة — رقم الاقتران:")
                .font(.subheadline)
            Text(pin)
                .font(.system(.largeTitle, design: .monospaced))
                .frame(maxWidth: .infinity)
            if !RafiSignTunnelCheck.isTunnelUp() {
                Text("شغّل الـVPN من LocalDevVPN وارجع — المحاولة تكمل من وين وكفت")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("افتح الإعدادات:").font(.footnote)
            Text("Settings").font(.footnote).foregroundStyle(.secondary)
            Text("ادخل على:").font(.footnote)
            Text("Privacy & Security").font(.footnote).foregroundStyle(.secondary)
            Text("اضغط:").font(.footnote)
            Text("Developer Mode").font(.footnote).foregroundStyle(.secondary)
            Text("راح تلقى اسم تطبيقنا — اضغط عليه:").font(.footnote)
            Text("Pair with RafiSign").font(.footnote).foregroundStyle(.secondary)
            Text("اكتب الرقم اللي فوك، واكتب رمز قفل جهازك إذا طلبه. بعدها ارجع هنا.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("إلغاء المحاولة", role: .cancel) { attempt.cancel() }
                .font(.footnote)
        case .failed(let code):
            Label(code == RafiSignPairingCode.settingsAbsent
                  ? "ما ظهر اسم التطبيق بالإعدادات — تأكد من الواي فاي والـVPN، وانتظر ٣٠ ثانية، وحاول مرة ثانية"
                  : "محاولة الاقتران ما كملت — حاول مرة ثانية، وإذا تكررت افتح a-Shell وشغّل سطر التثبيت",
                  systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(.orange)
            Button("حاول مرة ثانية") { _ = attempt.start() }
                .font(.footnote)
        case .completed:
            Label("تم الإصلاح — كلشي يشتغل مثل قبل", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }

    // MARK: Tier B (§3.5 copy verbatim)

    private var tierBBody: some View {
        Group {
            Text("جهازك يحتاج ملف اقتران ينعمل مرة وحدة من حاسبة. بعدها كلشي يشتغل من الجهاز.")
                .font(.subheadline)
            if case .lockdownOnly = state {
                let v = ProcessInfo.processInfo.operatingSystemVersion
                if v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 4) {
                    Text("الملف اللي عندك من النوع القديم — نظامك يحتاج ملف الاقتران عن بُعد. اعمله من الحاسبة بالنوع الجديد واستورده من رافي بوت")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            Text("الملف ينعمل من الحاسبة مرة وحدة، وينستورد من رافي بوت — بعدها التجديد والتثبيت يصيرون من الجهاز مثل غيرك")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Tier C (§3.5 copy verbatim)

    private var tierCBody: some View {
        Text("إصدار جهازك أقدم من اللي يشتغل عليه رافي ساين بدون حاسبة. حدّث النظام إذا يكدر جهازك، أو راجع رافي.")
            .font(.subheadline)
    }

    // MARK: Developer Mode prerequisite (§3.0, condensed)

    private var devModeGuidance: some View {
        Group {
            Text("الاقتران يحتاج وضع المطور مفعّل. إذا ما لقيت خيار الاقتران:")
                .font(.footnote)
            Text("افتح الإعدادات:").font(.footnote)
            Text("Settings").font(.footnote).foregroundStyle(.secondary)
            Text("ادخل على:").font(.footnote)
            Text("Privacy & Security").font(.footnote).foregroundStyle(.secondary)
            Text("انزل لآخر الشاشة واضغط:").font(.footnote)
            Text("Developer Mode").font(.footnote).foregroundStyle(.secondary)
            Text("شغّل الزر — الجهاز يعيد التشغيل، اضغط:").font(.footnote)
            Text("Restart").font(.footnote).foregroundStyle(.secondary)
            Text("بعد ما يشتغل وفتحت قفله، اضغط:").font(.footnote)
            Text("Turn On").font(.footnote).foregroundStyle(.secondary)
            Text("واكتب رمز قفل جهازك إذا طلبه").font(.footnote)
        }
    }
}
