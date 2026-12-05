import SwiftUI

/// لوحة رافي palette: deep palm green + fired clay on warm ivory.
/// (Never navy, never gold.)
enum Theme {
    static let palm = Color(red: 0.055, green: 0.302, blue: 0.180)   // #0e4d2e
    static let clay = Color(red: 0.710, green: 0.314, blue: 0.165)   // #b5502a
    static let ivory = Color(red: 0.980, green: 0.961, blue: 0.925)  // warm ivory
    static let card = Color.white
    static let ink = Color(red: 0.13, green: 0.12, blue: 0.10)
    static let softInk = Color(red: 0.42, green: 0.39, blue: 0.35)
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
