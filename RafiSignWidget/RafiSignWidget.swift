//
//  RafiSignWidget.swift
//  RafiSign 2.5.0 (B3-6) — the home-screen widget.
//
//  Shows the host certificate's days left (small + medium) and, on
//  medium, a second row opening the most recently launched guest
//  through the same livecontainer-launch deep link the WebClips and
//  quick actions use. The widget computes NOTHING about the
//  certificate itself: the host's health layer (RafiSignHealth)
//  publishes a snapshot into the app group on every evaluation and
//  this extension only renders it — so the widget can never drift
//  from the number the app shows. With no snapshot (the app has
//  never run) the widget says so instead of inventing a count.
//

import WidgetKit
import SwiftUI
import Security

// MARK: - Snapshot (host-written, widget-read)

struct RafiSignWidgetSnapshot {
    var daysRemaining: Double?
    var expiry: Date?
    var tier: String // RafiSignLadderTier raw value — the host's verdict
    var writtenAt: Date
    var guestName: String?
    var guestURLString: String?
}

enum RafiSignWidgetStore {
    /// Must match RafiSignWidgetSnapshot.key in the host target.
    static let snapshotKey = "RafiSignWidgetSnapshot.v1"

    static func load() -> RafiSignWidgetSnapshot? {
        guard let team = teamIdentifier() else { return nil }
        // Same candidate groups, in the host's own preference order
        // (LCSharedUtils.appGroupID prefers the SideStore group).
        // The host writes to exactly one suite — the one its
        // appGroupID resolves — so the snapshot key itself is the
        // selector; if both ever carried one, the fresher wins.
        let groups = [
            "group.com.SideStore.SideStore.\(team)",
            "group.com.rileytestut.AltStore.\(team)",
        ]
        var best: RafiSignWidgetSnapshot?
        for group in groups {
            guard let defaults = UserDefaults(suiteName: group),
                  let dict = defaults.dictionary(forKey: snapshotKey),
                  let snap = parse(dict) else { continue }
            if best == nil || snap.writtenAt > best!.writtenAt { best = snap }
        }
        return best
    }

    private static func parse(_ dict: [String: Any]) -> RafiSignWidgetSnapshot? {
        guard let tier = dict["tier"] as? String,
              let written = dict["writtenAt"] as? Double else { return nil }
        return RafiSignWidgetSnapshot(
            daysRemaining: dict["daysRemaining"] as? Double,
            expiry: (dict["expiry"] as? Double).map { Date(timeIntervalSince1970: $0) },
            tier: tier,
            writtenAt: Date(timeIntervalSince1970: written),
            guestName: dict["guestName"] as? String,
            guestURLString: dict["guestURL"] as? String
        )
    }

    /// The team identifier, derived with the same public-API
    /// keychain probe LCSharedUtils.teamIdentifier falls back to
    /// (a temporary item's access group carries the bundle seed ID
    /// as its first component). The probe item is deleted again,
    /// exactly as the host does it.
    private static func teamIdentifier() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "bundleSeedID",
            kSecAttrService as String: "",
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            status = SecItemAdd(query as CFDictionary, &result)
        }
        guard status == errSecSuccess,
              let dict = result as? [String: Any],
              let accessGroup = dict[kSecAttrAccessGroup as String] as? String else { return nil }
        SecItemDelete(query as CFDictionary)
        return accessGroup.components(separatedBy: ".").first
    }
}

// MARK: - Timeline

struct RafiSignEntry: TimelineEntry {
    let date: Date
    let snapshot: RafiSignWidgetSnapshot?
}

struct RafiSignProvider: TimelineProvider {
    func placeholder(in context: Context) -> RafiSignEntry {
        // No fabricated count as a placeholder: the honest no-data
        // state stands in until a real snapshot exists.
        RafiSignEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (RafiSignEntry) -> Void) {
        completion(RafiSignEntry(date: Date(), snapshot: RafiSignWidgetStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RafiSignEntry>) -> Void) {
        let now = Date()
        let snap = RafiSignWidgetStore.load()
        var entries = [RafiSignEntry(date: now, snapshot: snap)]
        if let snap, let expiry = snap.expiry, expiry > now {
            // One entry at every moment the displayed whole-day
            // count ticks over, plus the expiry moment itself, so
            // the number stays true for the certificate's whole
            // remaining life even if the host never runs again.
            // (The host also reloads all timelines on every health
            // evaluation, which is the normal refresh path.)
            var cursor = now
            while entries.count < 10, let next = nextChange(after: cursor, expiry: expiry) {
                entries.append(RafiSignEntry(date: next, snapshot: snap))
                if next >= expiry { break }
                cursor = next
            }
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }

    /// The next moment the floored day count changes: when the
    /// remaining time crosses a whole multiple of a day, or the
    /// expiry itself once less than a day remains. The +1 s keeps
    /// an entry landing exactly on a boundary from still computing
    /// the old count.
    private func nextChange(after now: Date, expiry: Date) -> Date? {
        let remaining = expiry.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let whole = floor(remaining / 86400)
        if whole >= 1 {
            return expiry.addingTimeInterval(-whole * 86400 + 1)
        }
        return expiry
    }
}

// MARK: - Views

struct RafiSignWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RafiSignEntry

    var body: some View {
        Group {
            if family == .systemMedium {
                mediumBody
            } else {
                certBlock
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    // The certificate block: header, the count, its state line.
    // On small this is the whole widget (a tap anywhere opens
    // RafiSign — WidgetKit's default); on medium it is the first
    // row's link content.
    private var certBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: isUrgent ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                    .foregroundStyle(tierColor)
                Text("شهادة رافي ساين")
                    .font(.caption.bold())
            }
            Spacer()
            if let snapshot = entry.snapshot {
                if isExpired(snapshot) {
                    Text("انتهت الشهادة")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Text("جدّدها من رافي ساين")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let days = wholeDays(snapshot) {
                    Text(daysText(days))
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(tierColor)
                    Text("لازم تتجدد قبل ما تخلص")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("الشهادة: ما انقرأت")
                        .font(.subheadline)
                    Text("افتح رافي ساين حتى تنقرأ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("افتح رافي ساين")
                    .font(.headline)
                Text("حتى تظهر حالة شهادتك هنا")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding()
    }

    private var mediumBody: some View {
        HStack(spacing: 12) {
            // Row 1: the certificate — opens RafiSign itself. The
            // host's URL dispatcher ignores unknown hosts, so this
            // link lands the user on the main interface (where the
            // health pill and «جدّد الشهادة هسه» live) and does
            // nothing else.
            Link(destination: URL(string: "livecontainer://home")!) {
                certBlock
            }
            if let snapshot = entry.snapshot,
               let name = snapshot.guestName,
               let urlString = snapshot.guestURLString,
               let url = URL(string: urlString) {
                Divider()
                // Row 2: the most recent guest, through its own
                // launch URL — the standard deep-link door, with
                // every gate the app applies to it.
                Link(destination: url) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("آخر تطبيق شغّلته")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.headline)
                            .lineLimit(2)
                        Spacer()
                        Label("شغّل", systemImage: "play.circle.fill")
                            .font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.vertical)
                }
            }
        }
    }

    // MARK: derived state — presentation only, from the snapshot

    /// The watchdog ladder's colours, as the B3-5 pill maps them:
    /// calm/watch green, warn orange, urge/critical/expired red,
    /// anything else secondary.
    private var tierColor: Color {
        switch entry.snapshot?.tier {
        case "calm", "watch": return .green
        case "warn": return .orange
        case "urge", "critical", "expired": return .red
        default: return .secondary
        }
    }

    private var isUrgent: Bool {
        ["urge", "critical", "expired"].contains(entry.snapshot?.tier ?? "")
    }

    private func isExpired(_ snapshot: RafiSignWidgetSnapshot) -> Bool {
        if snapshot.tier == "expired" { return true }
        guard let expiry = snapshot.expiry else { return false }
        return expiry <= entry.date
    }

    /// Whole days left as of THIS entry's date — recomputed from
    /// the expiry so scheduled entries stay truthful; the stored
    /// daysRemaining is only a fallback for a snapshot without an
    /// expiry, aged by the time since the host wrote it.
    private func wholeDays(_ snapshot: RafiSignWidgetSnapshot) -> Int? {
        let days: Double?
        if let expiry = snapshot.expiry {
            days = expiry.timeIntervalSince(entry.date) / 86400
        } else if let stored = snapshot.daysRemaining {
            days = stored - entry.date.timeIntervalSince(snapshot.writtenAt) / 86400
        } else {
            days = nil
        }
        guard let days, days >= 0 else { return nil }
        return Int(floor(days))
    }

    private func daysText(_ days: Int) -> String {
        switch days {
        case 0: return "باقي أقل من يوم"
        case 1: return "باقي يوم واحد"
        case 2: return "باقي يومين"
        default: return "باقي \(days.formatted()) يوم"
        }
    }
}

// MARK: - Widget

struct RafiSignCertWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RafiSignCertWidget", provider: RafiSignProvider()) { entry in
            RafiSignWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("شهادة رافي ساين")
        .description("كم باقي على شهادتك، وآخر تطبيق شغّلته.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct RafiSignWidgetBundle: WidgetBundle {
    var body: some Widget {
        RafiSignCertWidget()
    }
}
