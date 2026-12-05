import Foundation

/// The outcome of one finished action, shown as a banner so the
/// user always knows the press landed and what came of it.
/// `detail` is the action's own line (success) or the error text
/// (failure); the banner adds the «تم ✅» / «ما صار ❌» headline.
struct ActionOutcome: Identifiable {
    let id = UUID()
    let success: Bool
    let detail: String
}

/// Shared app state: the latest /status snapshot plus refresh plumbing.
/// One instance lives at the app root and is shared by every tab.
@MainActor
final class PanelStore: ObservableObject {
    @Published var status: PanelStatus?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?

    /// The action currently being sent/executed (e.g. "sleep",
    /// "display_on"), with its arg when it has one (reprint's file
    /// id). Buttons read these to show their in-flight state and to
    /// disable themselves — one action at a time, no double-fire.
    @Published var runningAction: String?
    @Published var runningArg: String?
    /// The last finished action's outcome. Stays on screen for a
    /// few seconds (see scheduleOutcomeDismiss), then clears.
    @Published var actionOutcome: ActionOutcome?

    private var outcomeDismissTask: Task<Void, Never>?
    private let api = PanelAPI()

    var hasToken: Bool {
        guard let token = KeychainStore.loadToken() else { return false }
        return !token.isEmpty
    }

    var isActionRunning: Bool { runningAction != nil }

    /// True when THIS button's action is the one in flight
    /// (arg must match too when the caller passes one).
    func isRunning(_ action: String, arg: String? = nil) -> Bool {
        guard runningAction == action else { return false }
        return arg == nil || runningArg == arg
    }

    func refresh() async {
        if status == nil {
            isLoading = true
        }
        defer { isLoading = false }
        do {
            let fresh = try await api.fetchStatus()
            status = fresh
            errorMessage = nil
            lastUpdated = Date()
        } catch PanelError.noToken {
            errorMessage = "ما عندك رمز محفوظ — روح للإعدادات وحطّ الرمز مرة وحدة"
        } catch {
            // Keep showing the last good snapshot if we have one,
            // but always surface the unreachable message.
            errorMessage = "الكالي ما يرد — يمكن نايم أو مطفي"
        }
    }

    /// Auto-refresh loop: refresh now, then every 30 seconds.
    /// Started from the root view's .task, so it is cancelled with the view.
    func autoRefreshLoop() async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if Task.isCancelled { break }
            await refresh()
        }
    }

    func perform(_ action: String, arg: String? = nil) async {
        // Backstop against double-fire; the buttons also disable
        // themselves off runningAction.
        guard runningAction == nil else { return }
        runningAction = action
        runningArg = arg
        actionOutcome = nil
        outcomeDismissTask?.cancel()
        defer {
            runningAction = nil
            runningArg = nil
        }
        do {
            try await api.perform(action: action, arg: arg)
            actionOutcome = ActionOutcome(success: true, detail: Self.successText(for: action))
            errorMessage = nil
        } catch PanelError.noToken {
            actionOutcome = ActionOutcome(
                success: false,
                detail: "ما عندك رمز محفوظ — روح للإعدادات وحطّ الرمز مرة وحدة"
            )
        } catch PanelError.serverError(let text) {
            // The agent answered with its own error text — show it
            // as-is instead of a generic line.
            actionOutcome = ActionOutcome(success: false, detail: text)
        } catch PanelError.badStatus(let code) {
            actionOutcome = ActionOutcome(success: false, detail: "الكالي رد برمز خطأ \(code)")
        } catch {
            actionOutcome = ActionOutcome(success: false, detail: "الكالي ما يرد — يمكن نايم أو مطفي")
        }
        scheduleOutcomeDismiss()
    }

    /// Keep the outcome banner up long enough to be read (≥4 s —
    /// we use 5), then clear it. A newer action cancels the timer.
    private func scheduleOutcomeDismiss() {
        outcomeDismissTask?.cancel()
        let id = actionOutcome?.id
        outcomeDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.actionOutcome?.id == id {
                self?.actionOutcome = nil
            }
        }
    }

    private static func successText(for action: String) -> String {
        switch action {
        case "sleep":
            return "انرسل أمر النوم — الكالي حينام هسه"
        case "off":
            return "انرسل أمر الإيقاف — الكالي حيطفى هسه"
        case "sleepuntil":
            return "انرسل — الكالي حينام ويرجع يشتغل بالوقت المحدد"
        case "display_off":
            return "انرسل — شاشة الكالي انطفأت"
        case "display_on":
            return "انرسل — شاشة الكالي اشتغلت"
        case "test_print":
            return "انرسلت صفحة الاختبار — الطابعة راح تطبعها هسه"
        case "reprint":
            return "انرسل — الملف حينطبع من جديد هسه"
        case "speed_test":
            return "بدأ فحص السرعة — النتيجة تظهر بقسم الشبكة بعد ثواني"
        case "all_off":
            return "انرسل — الكالي حينام وكلشي يوقف وياه"
        default:
            return "انرسل الأمر"
        }
    }
}
