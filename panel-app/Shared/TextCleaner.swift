import Foundation

// MARK: - اللصق الذكي — خط تنظيف النصوص (مشترك: الكيبورد + التطبيق)
//
// Pure, deterministic, Foundation-only — one pipeline shared by the
// keyboard's smart-paste chip, the clipboard panel's «لصق منظّف»,
// and the container app's «نسخ منظّف»:
//   • the whole string is one web URL → tracking parameters stripped
//     (functional parameters — YouTube's `v`, `t`, … — always kept)
//   • a phone-like string             → separators removed, compacted
//   • a message carrying a code       → only the code itself
//   • anything else                   → the text, trimmed
// This file touches NO pasteboard and NO network: callers own the
// privacy discipline (pasteboard content is read only on an explicit
// user tap, in the keyboard's chip handler).

public enum TextCleaner {

    public enum Kind {
        case url        // whole string was one URL (cleaned or as-is)
        case phone      // phone-like string, compacted
        case code       // a verification code was extracted
        case text       // plain text, trimmed
    }

    public struct Result {
        public let text: String
        public let kind: Kind
        /// True when `text` differs from the trimmed input.
        public let changed: Bool
    }

    // MARK: Pipeline

    public static func clean(_ raw: String) -> Result {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Result(text: raw, kind: .text, changed: false)
        }
        if let url = cleanedURL(trimmed) {
            return Result(text: url, kind: .url, changed: url != trimmed)
        }
        if let phone = compactedPhone(trimmed) {
            return Result(text: phone, kind: .phone, changed: phone != trimmed)
        }
        if let code = extractCode(from: trimmed) {
            return Result(text: code, kind: .code, changed: code != trimmed)
        }
        return Result(text: trimmed, kind: .text, changed: trimmed != raw)
    }

    public static func cleanedText(for raw: String) -> String {
        clean(raw).text
    }

    // MARK: Digit normalisation

    private static let latinDigitChars: [Character] = Array("0123456789")

    /// Arabic-Indic (٠١٢٣…) and Extended Arabic-Indic (۰۱۲۳…) digits
    /// become Latin digits; every other character passes through.
    public static func latinDigits(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0660...0x0669:
                out.append(latinDigitChars[Int(scalar.value - 0x0660)])
            case 0x06F0...0x06F9:
                out.append(latinDigitChars[Int(scalar.value - 0x06F0)])
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: URL cleaning (URLComponents-based, never regex surgery)

    /// Query parameters that exist only to track the click, never to
    /// change what the link opens. `utm_` is matched by prefix.
    private static let trackingParams: Set<String> = [
        "si", "fbclid", "gclid", "dclid", "igsh", "igshid",
        "ref", "ref_src", "spm", "mc_cid", "mc_eid", "feature", "pp",
    ]

    /// Returns the cleaned URL when `text` is exactly one web URL,
    /// or nil when it is not. When nothing needs stripping, the
    /// input comes back unchanged (callers compare for `changed`).
    public static func cleanedURL(_ text: String) -> String? {
        var working = text
        var addedScheme = false
        if URLComponents(string: text)?.scheme == nil {
            // Schemeless link (youtube.com/watch?v=…): parse it under
            // a borrowed scheme, then hand the scheme back at the end.
            guard !text.contains(where: { $0.isWhitespace }),
                  text.contains(".") else { return nil }
            working = "https://" + text
            addedScheme = true
        }
        guard var components = URLComponents(string: working),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        guard let items = components.queryItems, !items.isEmpty else {
            return text
        }
        let kept = items.filter { item in
            let name = item.name.lowercased()
            return !trackingParams.contains(name) && !name.hasPrefix("utm_")
        }
        guard kept.count != items.count else { return text }
        components.queryItems = kept.isEmpty ? nil : kept
        guard let rebuilt = components.string else { return text }
        if addedScheme, rebuilt.hasPrefix("https://") {
            return String(rebuilt.dropFirst("https://".count))
        }
        return rebuilt
    }

    // MARK: Phone compaction

    /// A phone-like string: an optional leading +, then only digits,
    /// spaces, dashes and parentheses, with 7–15 digits in total
    /// (Arabic-Indic digits count — they are normalised first).
    /// Returns the compacted form (+ and Latin digits only), or nil.
    public static func compactedPhone(_ text: String) -> String? {
        let latin = latinDigits(text)
        var digits = ""
        var hasPlus = false
        var position = 0
        for ch in latin {
            if ch == "+" {
                guard position == 0, !hasPlus else { return nil }
                hasPlus = true
            } else if ch.isASCII && ch.isNumber {
                digits.append(ch)
            } else if ch == " " || ch == "-" || ch == "(" || ch == ")" {
                continue
            } else {
                return nil
            }
            position += 1
        }
        guard digits.count >= 7, digits.count <= 15 else { return nil }
        return (hasPlus ? "+" : "") + digits
    }

    // MARK: Verification-code extraction

    /// The words that mark a digit run as a verification code.
    private static let codeKeywords = [
        "رمز", "كود", "تحقق", "code", "otp", "verification",
    ]

    /// Extracts the one clear verification code from a longer
    /// message, or nil. Candidates are maximal digit runs of 4–8
    /// (Arabic-Indic digits are normalised to Latin first, so the
    /// result is always Latin). Exactly one candidate → that code.
    /// Several candidates → only a code keyword in the text right
    /// before one of them (after the previous digit run, at most 30
    /// characters back) disambiguates; anything else is ambiguous
    /// and returns nil, so the caller falls back to a raw paste.
    public static func extractCode(from text: String) -> String? {
        let latin = latinDigits(text)
        let chars = Array(latin)
        // All maximal digit runs, with their character spans.
        var runs: [(digits: String, start: Int, end: Int)] = []
        var i = 0
        while i < chars.count {
            if chars[i].isASCII && chars[i].isNumber {
                var j = i
                var digits = ""
                while j < chars.count && chars[j].isASCII && chars[j].isNumber {
                    digits.append(chars[j])
                    j += 1
                }
                runs.append((digits: digits, start: i, end: j))
                i = j
            } else {
                i += 1
            }
        }
        let candidateIndexes = runs.indices.filter {
            runs[$0].digits.count >= 4 && runs[$0].digits.count <= 8
        }
        if candidateIndexes.count == 1 {
            return runs[candidateIndexes[0]].digits
        }
        guard candidateIndexes.count > 1 else { return nil }
        let adjacent = candidateIndexes.filter { idx in
            let candidate = runs[idx]
            let prevEnd = idx > 0 ? runs[idx - 1].end : 0
            guard candidate.start > prevEnd else { return false }
            var window = String(chars[prevEnd..<candidate.start]).lowercased()
            if window.count > 30 { window = String(window.suffix(30)) }
            return codeKeywords.contains { window.contains($0) }
        }
        return adjacent.count == 1 ? runs[adjacent[0]].digits : nil
    }
}
