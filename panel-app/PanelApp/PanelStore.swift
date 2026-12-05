import Foundation

/// Shared app state: the latest /status snapshot plus refresh plumbing.
/// One instance lives at the app root and is shared by every tab.
@MainActor
final class PanelStore: ObservableObject {
    @Published var status: PanelStatus?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?
    @Published var actionMessage: String?

    private let api = PanelAPI()

    var hasToken: Bool {
        guard let token = KeychainStore.loadToken() else { return false }
        return !token.isEmpty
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
        do {
            try await api.perform(action: action, arg: arg)
            switch action {
            case "sleep":
                actionMessage = "انرسل أمر النوم — الكالي حينام هسه"
            case "off":
                actionMessage = "انرسل أمر الإيقاف — الكالي حيطفى هسه"
            case "sleepuntil":
                actionMessage = "انرسل — الكالي حينام ويرجع يشتغل بالوقت المحدد"
            case "display_off":
                actionMessage = "انرسل — شاشة الكالي انطفأت"
            case "display_on":
                actionMessage = "انرسل — شاشة الكالي اشتغلت"
            case "test_print":
                actionMessage = "انرسلت صفحة الاختبار — الطابعة راح تطبعها هسه"
            case "reprint":
                actionMessage = "انرسل — الملف حينطبع من جديد هسه"
            case "speed_test":
                actionMessage = "بدأ فحص السرعة — النتيجة تظهر بقسم الشبكة بعد ثواني"
            case "all_off":
                actionMessage = "انرسل — الكالي حينام وكلشي يوقف وياه"
            default:
                actionMessage = "انرسل الأمر"
            }
            errorMessage = nil
        } catch PanelError.noToken {
            actionMessage = nil
            errorMessage = "ما عندك رمز محفوظ — روح للإعدادات وحطّ الرمز مرة وحدة"
        } catch {
            actionMessage = nil
            errorMessage = "الكالي ما يرد — يمكن نايم أو مطفي"
        }
    }
}
