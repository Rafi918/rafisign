//
//  RafiSignWordings.swift
//  RafiSign batch 1 — user-facing card texts that the specs fix
//  verbatim ("ship as-is or better, never softer"). Every string here
//  is copied from its spec; changing one is a spec change, not an edit.
//  Sources: repair-rope.md §9 (W1–W6), refresh-hardening.md §4 (iOS 27
//  card) and §5.3 (R5–R7), repair-rope.md §3.2 (ladder notifications).
//

import Foundation

enum RafiSignWordings {
    // repair-rope §9 W2 — tunnel down.
    static let w2TunnelDown = "الاتصال المحلي (LocalDevVPN) مطفي. هذا الشي الآيفون ما يسمح لأي تطبيق يشغّله عنك. افتح LocalDevVPN وفعّل الاتصال، وارجع هنا — أنا أكمّل التصليح من وين وكف."

    // repair-rope §9 W3 — new 503 wave.
    static let w3ServerWave = "Apple غيّرت قواعد تسجيل الدخول من يمها، وكل الخوادم ترد نفس الرفض. هذا مو عطل بجهازك ولا بإعداداتك، وما ينحل من داخل التطبيق — ينحل بتحديث من عدنا. لا تعيد المحاولة هواية حتى ما ينقفل حسابك. اضغط «إرسال تقرير لرافي» حتى يوصلنا الدليل ونصلحه."

    // repair-rope §9 W4 — 401 persists after the ladder.
    static let w4Persistent401 = "تسجيل الدخول يفشل بخطأ 401 حتى بعد ما جرّبنا كل الإصلاحات المعروفة. هاي مشكلة موثّقة بهذا النظام ولسا ما الها حل رسمي. بياناتك وتطبيقاتك بمكانها — بس الدخول متوقف. أرسل التقرير لرافي حتى نتابعها من يمنا."

    // repair-rope §9 W5 — account locked.
    static let w5AccountLocked = "حساب Apple انقفل مؤقتاً من كثرة المحاولات. ما أكدر أفتحه عنك — افتح iforgot.apple.com من جهاز موثوق وافتح القفل، وانتظر شوية، وبعدها حاول مرة وحدة بس."

    // repair-rope §9 W6 — iOS updated past 27.2.1.
    static let w6PastBoundary = "هذا الآيفون تحدّث أبعد من 27.2.1. RafiSign مبني ومفحوص على 27.2.1 بس، وما أكدر أرجّع النظام ليوره. بعض الشغلات قد تشتغل وبعضها لا — أرسل التقرير قبل ما تسوي أي خطوة."

    // refresh-hardening §4 — the iOS 27 warning card, verbatim.
    static let ios27Warning = "جهازك على iOS 27 — هذا النظام بعدُه مو بالدعم الرسمي لأدوات التوقيع، فالتجديد التلقائي (الاختصارات) بيه مشاكل موثّقة بهذا الإصدار ولسا ما انثبت عند أي أحد. التثبيت وتسجيل الدخول والتجديد اليدوي مجرّبة بإيدنا على 27.2.1 واشتغلت — بس لا تعتمد إن التجديد يصير وانت نايم. تطبيقاتك وبياناتك ما تنمس، وRafiBoot موجود كحبل رجعة. إذا بعدك ما حدّثت لهذا النظام: لا تحدّث. إذا أنت عليه أصلاً: كمّل، وأنا أراقب الشهادة وأنبّهك قبل ما تخلص."

    // refresh-hardening §5.3 R6 — iOS 27 weekly manual refresh card.
    static let ios27WeeklyReminder = "التجديد التلقائي على نظامك (iOS 27) بيه مشكلة معروفة ولسا ما الها حل رسمي. جدّد بإيدك: افتح RafiSign واضغط «جدّد هسه» مرة بالأسبوع."

    // refresh-hardening §5.3 R5 — phone gone for the whole window.
    static let r5PhoneGone = "الشهادة خلصت لأن التلفون ما اتصل أسبوع. بياناتك وتطبيقاتك موجودة — وصّل LocalDevVPN واضغط «إصلاح»، ترجع كلها."

    // repair-rope §3.2 — ladder notifications.
    static let notifyT48 = "الشهادة تخلص بعد يومين — افتح RafiSign وخلّي LocalDevVPN مشتغل"
    static let notifyT24 = "الشهادة تخلص باجر — افتح RafiSign وخلّي LocalDevVPN مشتغل واضغط «جدّد هسه»"
    static let notifyT12 = "الشهادة تخلص بعد ساعات — افتح RafiSign هسه وخلّي LocalDevVPN مشتغل واضغط «جدّد هسه»"
    /// 2.6.0 (Zeus take ⑤): the launch verdict for an automated
    /// attempt that never proved itself within 24 h.
    static let notifyRefreshUnverified = "آخر تجديد تلقائي ما تأكد نجاحه — افتح RafiSign واضغط «جدّد هسه» والـ VPN مشتغل"

    // repair-rope §3.1 B-class tell for a refresh that landed only at a
    // late escalation tier.
    static let lateTierRefreshLanded = "انجددت الشهادة بالمحاولة الأخيرة — خلّي التطبيق ينفتح مرة باليومين الجاية"

    // batch251-spec W4 fix shape 5 (F-B) — the synthetic window
    // PiP's honest scope, stated wherever that PiP is offered
    // (the per-app auto-PiP toggle's caption; mirrored as a
    // literal in the decorated window's long-press menu, whose
    // ObjC cannot read this enum): the floating window's picture
    // lives inside RafiSign; sound continues outside; the
    // picture returns on return.
    static let pipScope = "صورة النافذة العائمة تبقى داخل رافي ساين — الصوت يكمّل برّه، والصورة ترجع من ترجع للتطبيق"
}
