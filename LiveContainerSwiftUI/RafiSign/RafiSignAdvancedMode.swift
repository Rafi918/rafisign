//
//  RafiSignAdvancedMode.swift
//  RafiSign 2.5.0 (Wave E) — batch-3 B3-1: the danger-settings lock.
//
//  In Friends Mode every setup-breaking control in Settings is
//  HIDDEN — certificate import/remove, the multi-LC screen, the
//  multitask mode picker and its expert sliders, the JIT enabler
//  picker and its server/UDID fields, the don't-sign toggle — until
//  the student (or Rafi, helping) deliberately unlocks Advanced Mode
//  from the small grey row at the very bottom of Settings, under the
//  credits:
//
//      تفعيل الوضع المتقدم (خطر)
//      للمبرمجين فقط
//
//  The unlock is IN-MEMORY ONLY: this static is the whole store.
//  Nothing is persisted, so a cold start relocks by construction
//  (the spec's auto-relock), and switching off in place is just
//  setting it back. There is deliberately no defaults key for this —
//  a persisted unlock would survive exactly the cold start the spec
//  wants to relock on.
//

import Foundation

enum RafiSignAdvancedMode {
    /// Session-only unlock state. False at every process start.
    static var isUnlocked = false

    static func unlock() {
        isUnlocked = true
        RafiSignHistory.record(kind: "advanced-mode", outcome: "info",
                               detail: "advanced mode unlocked from the Settings reveal row")
    }

    static func lock() {
        isUnlocked = false
        RafiSignHistory.record(kind: "advanced-mode", outcome: "info",
                               detail: "advanced mode switched off in place")
    }

    /// The one gate every B3-1 surface consults: outside Friends
    /// Mode (Rafi's own developer installs) nothing is ever hidden;
    /// inside it, only an unlocked session sees the danger surfaces.
    static var dangerSurfacesVisible: Bool {
        !RafiSignMode.friendsModeEnabled || isUnlocked
    }
}
