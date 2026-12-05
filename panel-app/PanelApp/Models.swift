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
    /// v1.1 sections — ALL optional: agents older than v1.1 don't send
    /// them, and every one decodes tolerantly so a bad shape can never
    /// sink the whole status.
    var printer: PrinterStatus?
    var wifiDevices: [WifiDevice]?
    var speed: SpeedStatus?
    var adblock: AdblockStatus?
    var bots: [BotStatus]?
    /// v1.2 sections — optional like everything else: the agent adds
    /// them when it can, and the UI hides whatever is absent.
    var printArchive: [PrintArchiveItem]?
    var tv: TVStatus?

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
        case printer
        case wifiDevices = "wifi_devices"
        case speed
        case adblock
        case bots
        case printArchive = "print_archive"
        case tv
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
        // v1.1 sections, same tolerant pattern.
        printer = (try? c.decodeIfPresent(PrinterStatus.self, forKey: .printer)) ?? nil
        wifiDevices = (try? c.decodeIfPresent([WifiDevice].self, forKey: .wifiDevices)) ?? nil
        speed = (try? c.decodeIfPresent(SpeedStatus.self, forKey: .speed)) ?? nil
        adblock = (try? c.decodeIfPresent(AdblockStatus.self, forKey: .adblock)) ?? nil
        bots = (try? c.decodeIfPresent([BotStatus].self, forKey: .bots)) ?? nil
        printArchive = (try? c.decodeIfPresent([PrintArchiveItem].self, forKey: .printArchive)) ?? nil
        tv = (try? c.decodeIfPresent(TVStatus.self, forKey: .tv)) ?? nil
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
    var channelHeal: JobState?
    var homeAdblock: JobState?

    enum CodingKeys: String, CodingKey {
        case morningPrint = "morning_print"
        case channelHeal = "channel_heal"
        case homeAdblock = "home_adblock"
    }
}

// MARK: - v1.1 sections (all optional in the payload)

/// Printer state from the agent's `printer` object: CUPS queue
/// `brother` on Kali + today's count from the print-factory log.
struct PrinterStatus: Decodable {
    var online: Bool?
    var queueJobs: Int?
    var printedToday: Int?
    /// v1.2: ink levels + paper state, when the agent can read them.
    var supplies: PrinterSupplies?

    enum CodingKeys: String, CodingKey {
        case online
        case queueJobs = "queue_jobs"
        case printedToday = "printed_today"
        case supplies
    }
}

/// Ink + paper state of the Brother printer (v1.2).
struct PrinterSupplies: Decodable {
    var ink: [InkLevel]?
    /// "ok" | "empty" | "unknown"
    var paper: String?
}

/// One ink marker's remaining level (0–100).
struct InkLevel: Decodable {
    var name: String?
    var level: Int?

    /// Arabic display name for the marker; unknown names pass through raw.
    var displayName: String {
        let raw = (name ?? "").trimmingCharacters(in: .whitespaces)
        let v = raw.lowercased()
        if v.contains("black") || v == "bk" || v == "k" { return "أسود" }
        if v.contains("cyan") || v == "c" { return "سماوي" }
        if v.contains("magenta") || v == "m" { return "وردي" }
        if v.contains("yellow") || v == "y" { return "أصفر" }
        return raw.isEmpty ? "حبر" : raw
    }

    var clampedLevel: Int {
        min(max(level ?? 0, 0), 100)
    }
}

/// One device seen on the home LAN (ARP / DHCP lease on Kali).
/// `lastSeen` is epoch seconds of the last poll where the device
/// answered; nil when it has only been seen stale so far.
struct WifiDevice: Decodable, Identifiable {
    var name: String?
    var ip: String?
    var mac: String?
    var lastSeen: Double?

    var id: String { mac ?? ip ?? UUID().uuidString }

    enum CodingKeys: String, CodingKey {
        case name
        case ip
        case mac
        case lastSeen = "last_seen"
    }

    /// Display name: the known name if any, else the IP address.
    var displayName: String {
        if let name, !name.isEmpty { return name }
        return ip ?? "جهاز"
    }
}

/// Last speed-check result kept by the agent (`at` = epoch seconds).
struct SpeedStatus: Decodable {
    var downMbps: Double?
    var pingMs: Double?
    var at: Double?
    /// v1.2: past checks for the history chart (oldest → newest).
    var history: [SpeedPoint]?

    enum CodingKeys: String, CodingKey {
        case downMbps = "down_mbps"
        case pingMs = "ping_ms"
        case at
        case history
    }
}

/// One past speed check. `at` arrives as a STRING timestamp here
/// (unlike SpeedStatus.at, which is epoch seconds).
struct SpeedPoint: Decodable {
    var at: String?
    var downMbps: Double?
    var pingMs: Double?

    enum CodingKeys: String, CodingKey {
        case at
        case downMbps = "down_mbps"
        case pingMs = "ping_ms"
    }

    var dateValue: Date? {
        at.flatMap { parseServerDate($0) }
    }
}

/// Today's DNS ad-block counters from the dnsmasq log on Kali.
struct AdblockStatus: Decodable {
    var blockedToday: Int?
    var queriesToday: Int?

    enum CodingKeys: String, CodingKey {
        case blockedToday = "blocked_today"
        case queriesToday = "queries_today"
    }
}

// MARK: - v1.2 sections (all optional in the payload)

/// One file in the print archive — a past print-factory output the
/// agent can reprint on demand (POST /action reprint, arg = id).
struct PrintArchiveItem: Decodable, Identifiable {
    var rawId: String?
    var name: String?
    /// Server timestamp string (see parseServerDate for the shapes).
    var date: String?
    var pages: Int?

    var id: String { rawId ?? name ?? "archive-item" }

    enum CodingKeys: String, CodingKey {
        case rawId = "id"
        case name
        case date
        case pages
    }
}

/// TV channel self-heal state from the agent's `tv` object.
struct TVStatus: Decodable {
    /// Server timestamp string of the last channel-heal run.
    var lastHeal: String?
    var alive: Int?
    var total: Int?
    /// True once the healed list has been pushed to the TV box.
    var pushed: Bool?

    enum CodingKeys: String, CodingKey {
        case lastHeal = "last_heal"
        case alive
        case total
        case pushed
    }
}

/// One bot's state as Kali can honestly see it: "running" only when a
/// matching process is alive on Kali itself; bots deployed elsewhere
/// report "unknown" — never a guess.
struct BotStatus: Decodable, Identifiable {
    var name: String?
    var state: String?

    var id: String { name ?? UUID().uuidString }

    var isRunning: Bool {
        (state ?? "").lowercased() == "running"
    }

    var label: String {
        switch (state ?? "").lowercased() {
        case "running": return "شغّال"
        case "stopped", "off": return "واقف"
        default: return "غير معروف"
        }
    }
}
