import Foundation

// MARK: - /status response model
// Shape verified against the LIVE panel-agent /status JSON (2026-12-05):
//   device: String, state: String, temp_max_c: number,
//   temp_sources_c: [number] (one per sensor, 16 on the Dell),
//   uptime_seconds: number, load: [String] (e.g. ["0.93","0.75","0.48"]),
//   battery: {percent, status, health_percent, ac_online},
//   powerbrain: PLAIN STRING (latest powerbrain status line),
//   powerbrain_log_tail: [String] — TOP-LEVEL key, not inside powerbrain,
//   power_events_tail: [String], power_cuts_today: number,
//   jobs: {morning_print, cinema, home_adblock, channel_heal} as strings.
// Decoding stays lenient: a malformed optional field must never sink the
// whole status decode.

struct PanelStatus: Decodable {
    var device: String?
    var state: String?
    var tempMaxC: Double?
    var tempSourcesC: [Double]?
    var uptimeSeconds: Double?
    var load: FlexLoad?
    var battery: BatteryStatus?
    /// Latest powerbrain status line, e.g. "2026-12-05 00:59:26 max_temp=55C".
    var powerbrain: String?
    /// Tail of /var/log/powerbrain.log — top-level key in the payload.
    var powerbrainLogTail: [String]
    var powerEventsTail: [String]
    var powerCutsToday: Int
    var jobs: JobsStatus?
    /// Monitor power state from the agent's `display_on` field.
    /// Absent on older agent builds — nil then, and the UI falls back
    /// to separate on/off buttons instead of a state-driven toggle.
    var displayOn: Bool?

    enum CodingKeys: String, CodingKey {
        case device
        case state
        case tempMaxC = "temp_max_c"
        case tempSourcesC = "temp_sources_c"
        case uptimeSeconds = "uptime_seconds"
        case load
        case battery
        case powerbrain
        case powerbrainLogTail = "powerbrain_log_tail"
        case powerEventsTail = "power_events_tail"
        case powerCutsToday = "power_cuts_today"
        case jobs
        case displayOn = "display_on"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        tempMaxC = try c.decodeIfPresent(Double.self, forKey: .tempMaxC)
        tempSourcesC = (try? c.decodeIfPresent([Double].self, forKey: .tempSourcesC)) ?? nil
        uptimeSeconds = try c.decodeIfPresent(Double.self, forKey: .uptimeSeconds)
        load = try c.decodeIfPresent(FlexLoad.self, forKey: .load)
        battery = try c.decodeIfPresent(BatteryStatus.self, forKey: .battery)
        // powerbrain is a plain string in the real payload; decode tolerantly
        // so an unexpected shape can never fail the whole status (was FATAL:
        // it used to be decoded as an object and threw on every live reply).
        powerbrain = (try? c.decodeIfPresent(String.self, forKey: .powerbrain)) ?? nil
        powerbrainLogTail = (try? c.decodeIfPresent([String].self, forKey: .powerbrainLogTail)) ?? nil ?? []
        powerEventsTail = (try? c.decodeIfPresent([String].self, forKey: .powerEventsTail)) ?? nil ?? []
        if let n = (try? c.decodeIfPresent(Int.self, forKey: .powerCutsToday)) ?? nil {
            powerCutsToday = n
        } else if let d = (try? c.decodeIfPresent(Double.self, forKey: .powerCutsToday)) ?? nil {
            powerCutsToday = Int(d)
        } else {
            powerCutsToday = 0
        }
        jobs = try c.decodeIfPresent(JobsStatus.self, forKey: .jobs)
        // Optional on purpose: older agents don't send display_on, and a
        // wrong-typed value must never sink the whole status decode.
        displayOn = (try? c.decodeIfPresent(Bool.self, forKey: .displayOn)) ?? nil
    }
}

struct BatteryStatus: Decodable {
    var percent: Double?
    var status: String?
    var healthPercent: Double?
    var acOnline: Bool?

    enum CodingKeys: String, CodingKey {
        case percent
        case status
        case healthPercent = "health_percent"
        case acOnline = "ac_online"
    }
}

/// `load` arrives as an array of numeric STRINGS (["0.93","0.75","0.48"] —
/// the agent formats /proc/loadavg fields as text). Also tolerates
/// [Double], a single number, or a space-separated string.
struct FlexLoad: Decodable {
    var values: [Double]

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let arr = try? c.decode([Double].self) {
            values = arr
        } else if let strs = try? c.decode([String].self) {
            values = strs.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        } else if let single = try? c.decode(Double.self) {
            values = [single]
        } else if let text = try? c.decode(String.self) {
            values = text.split(separator: " ").compactMap { Double($0) }
        } else {
            values = []
        }
    }

    var shortText: String {
        values.prefix(3).map { String(format: "%.2f", $0) }.joined(separator: "  ")
    }
}

/// A job state may be a string ("installed", "not_installed", "running"…)
/// or a plain bool.
enum JobState: Decodable {
    case text(String)
    case flag(Bool)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) {
            self = .flag(b)
        } else if let s = try? c.decode(String.self) {
            self = .text(s)
        } else {
            self = .text("")
        }
    }

    var isActive: Bool {
        switch self {
        case .flag(let b):
            return b
        case .text(let s):
            let v = s.lowercased()
            return ["installed", "active", "running", "on", "yes", "enabled", "ok"].contains(v)
        }
    }

    /// Plain Arabic label for the raw state.
    var label: String {
        switch self {
        case .flag(let b):
            return b ? "شغّالة" : "واقفة"
        case .text(let s):
            switch s.lowercased() {
            case "installed": return "مثبّتة"
            case "not_installed", "not installed", "missing": return "غير مثبّتة"
            case "active", "running": return "شغّالة"
            case "enabled": return "مفعّلة"
            case "disabled": return "معطّلة"
            case "on": return "شغّالة"
            case "off": return "واقفة"
            case "ok": return "تمام"
            case "": return "—"
            default: return s
            }
        }
    }
}

struct JobsStatus: Decodable {
    var morningPrint: JobState?
    var cinema: JobState?
    var channelHeal: JobState?
    var homeAdblock: JobState?

    enum CodingKeys: String, CodingKey {
        case morningPrint = "morning_print"
        case cinema
        case channelHeal = "channel_heal"
        case homeAdblock = "home_adblock"
    }
}
