import SwiftUI

/// «رافي» palette — Carbon×Volt (1.4.0, the merged app's identity):
/// carbon #101208 surfaces, volt #C9F24E primary accent, coral
/// #E04A08 accent-only (danger / secondary actions), cold white
/// #F4F6EE text. Token NAMES are unchanged from the palm/clay era so
/// every view reskins through this one file: palm→volt, clay→coral,
/// ivory→carbon (screen background), card→raised carbon, ink→cold
/// white, softInk→muted sage. Labels that sat WHITE on a palm fill
/// were flipped to carbon-on-volt at their call sites (volt is a
/// light fill; white on it is unreadable).
enum Theme {
    static let palm = Color(red: 0.788, green: 0.949, blue: 0.306)   // volt #C9F24E
    static let clay = Color(red: 0.878, green: 0.290, blue: 0.031)   // coral #E04A08
    static let ivory = Color(red: 0.063, green: 0.071, blue: 0.031)  // carbon #101208
    static let card = Color(red: 0.106, green: 0.118, blue: 0.067)   // raised carbon #1B1E11
    static let ink = Color(red: 0.957, green: 0.965, blue: 0.933)    // cold white #F4F6EE
    static let softInk = Color(red: 0.608, green: 0.631, blue: 0.518) // muted sage
}

/// A simple ivory card with a title row and content.
struct PanelCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundStyle(Theme.palm)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 6, x: 0, y: 2)
    }
}

/// Big number + label, used on the home screen.
struct StatBlock: View {
    let value: String
    let label: String
    var tint: Color = Theme.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.softInk)
        }
    }
}

/// Formats a clock time as 12-hour with Arabic ص/م markers.
/// DISPLAY ONLY — API payloads keep 24-hour HH:MM
/// (see PowerView.apiTimeString).
func formatTime12h(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ar")
    formatter.amSymbol = "ص"
    formatter.pmSymbol = "م"
    formatter.dateFormat = "h:mm a"
    return formatter.string(from: date)
}

/// Server log lines arrive with 24-hour timestamps
/// ("2026-12-05 00:59:26 …"). DISPLAY ONLY: rewrite the first
/// HH:MM:SS to 12-hour with ص/م and leave the rest of the line —
/// including the date — untouched. Lines without a timestamp
/// pass through unchanged.
func formatLogLine(_ line: String) -> String {
    let pattern = #"(\d{2}):(\d{2}):(\d{2})"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
          match.numberOfRanges == 4,
          let fullRange = Range(match.range, in: line),
          let hourRange = Range(match.range(at: 1), in: line),
          let minuteRange = Range(match.range(at: 2), in: line),
          let hour = Int(line[hourRange]) else {
        return line
    }
    let minute = line[minuteRange]
    let hour12 = hour % 12 == 0 ? 12 : hour % 12
    let symbol = hour < 12 ? "ص" : "م"
    return line.replacingCharacters(in: fullRange, with: "\(hour12):\(minute) \(symbol)")
}

/// Parses a server timestamp string into a Date. The agent sends a
/// few shapes: ISO-8601 ("2026-12-05T13:30:00" / with Z / fractional
/// seconds), "yyyy-MM-dd HH:mm:ss", or a bare epoch-seconds string.
/// Returns nil for anything else — callers hide the UI then.
func parseServerDate(_ raw: String) -> Date? {
    let text = raw.trimmingCharacters(in: .whitespaces)
    if text.isEmpty { return nil }
    if let epoch = Double(text) {
        return Date(timeIntervalSince1970: epoch)
    }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = iso.date(from: text) { return d }
    iso.formatOptions = [.withInternetDateTime]
    if let d = iso.date(from: text) { return d }
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
        df.dateFormat = fmt
        if let d = df.date(from: text) { return d }
    }
    return nil
}

/// Display form of a server timestamp: "اليوم ٥:٣٠ م", "أمس ٩:٠٥ ص",
/// or "٥ ديسمبر ٥:٣٠ م" — always 12-hour with ص/م. Unparseable input
/// falls back to the log-line rewrite (which 12-hour-ifies an embedded
/// HH:MM:SS) and then to the raw string.
func formatServerTimestamp(_ raw: String) -> String {
    guard let date = parseServerDate(raw) else { return formatLogLine(raw) }
    let cal = Calendar.current
    let day: String
    if cal.isDateInToday(date) {
        day = "اليوم"
    } else if cal.isDateInYesterday(date) {
        day = "أمس"
    } else {
        let df = DateFormatter()
        df.locale = Locale(identifier: "ar")
        df.dateFormat = "d MMMM"
        day = df.string(from: date)
    }
    return "\(day) \(formatTime12h(date))"
}

/// The one action-feedback banner, shared by every tab that can
/// fire an action (الطاقة / الوظائف / الشبكة). While an action is
/// in flight it shows a spinner + «جارٍ التنفيذ…»; when it lands it
/// shows the outcome — «تم ✅» + the action's line, or «ما صار ❌» +
/// the error text — and PanelStore keeps it up ≥4 s. Renders
/// nothing when there is nothing to report.
struct ActionFeedbackBar: View {
    let runningAction: String?
    let outcome: ActionOutcome?

    var body: some View {
        if runningAction != nil {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(Theme.palm)
                Text("جارٍ التنفيذ…")
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.palm.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if let outcome {
            HStack(spacing: 10) {
                Image(systemName: outcome.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(outcome.success ? Theme.palm : Theme.clay)
                VStack(alignment: .leading, spacing: 2) {
                    Text(outcome.success ? "تم ✅" : "ما صار ❌")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.ink)
                    Text(outcome.detail)
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background((outcome.success ? Theme.palm : Theme.clay).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// Formats an uptime in seconds into a short Arabic string.
func formatUptime(_ seconds: Double) -> String {
    let total = Int(seconds)
    let days = total / 86400
    let hours = (total % 86400) / 3600
    let minutes = (total % 3600) / 60
    if days > 0 {
        return "\(days) يوم و \(hours) ساعة"
    }
    if hours > 0 {
        return "\(hours) ساعة و \(minutes) دقيقة"
    }
    return "\(minutes) دقيقة"
}
