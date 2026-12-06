//
//  RafiSignHomeView.swift
//  RafiSign 2.6.0 (Zeus take ⑫) — the storefront Friends Mode home.
//
//  Rafi, holding Zeus's home next to ours: «باع شاشته شلون مرتبه…
//  خما مالتنا من جيل التسعينات». The machinery under our apps list
//  was never the problem — the FACE was. This view is that face,
//  modelled on the storefront layout (oversized title, a featured
//  carousel with icon-pattern art + a dark info bar, sectioned app
//  rows with tinted action pills) and built ONLY from handlers
//  that already exist:
//
//  2.6.1 (device-proven fixes, 2026-12-06): the featured art is
//  a gradient + an icon/letter TILE (never a full-bleed icon or
//  a giant glyph again); the catalog section renders only
//  after its load cycle, from records floored by this build's
//  bundled catalog (see resolvedEntries), with pills decided
//  by the shared model verdict (`catalogAction()`); pill tints
//  are vivid-floored. The floating tab bar is gone — LCTabView
//  themes the one native bar instead.
//
//  - Status/renewal: `RafiSignStatusHeader`, embedded unchanged.
//  - Guest launch: `LCAppModel.runApp()` — the same model entry
//    the guest panel uses; no launch logic is re-implemented.
//  - Guest icons: `appInfo.iconIsDarkIcon` + `IconImageView`,
//    upstream's own row rendering.
//  - Catalog «احصل»: the catalog tab's install route verbatim
//    (token-bound pending context + the install deep link + the
//    Apps tab), with the same J1 first-install card offer.
//  - Catalog «حدّث»: `RafiSignUpdates.installOffer`, as everywhere.
//  - Standalones: `RafiSignRealAppsSection`, embedded unchanged.
//
//  Palette is OURS (palm + clay on warm ivory; a warm near-black
//  in dark mode) — layout inspiration only: none of Zeus's skin,
//  catalogue content, or branding is here. Per-app pill tints are
//  derived from the guest's OWN icon (its average colour, clamped
//  for legibility); catalog entries carry no icon asset in the
//  catalog data, so their pills use the clay accent — never an
//  invented colour.
//

import SwiftUI

enum RafiSignPalette {
    static let palm = Color(red: 0x0E / 255, green: 0x4D / 255, blue: 0x2E / 255)
    static let clay = Color(red: 0xB5 / 255, green: 0x50 / 255, blue: 0x2A / 255)
    static let ivory = Color(red: 0xFA / 255, green: 0xF5 / 255, blue: 0xEC / 255)
    static let darkSurface = Color(red: 0x1D / 255, green: 0x1A / 255, blue: 0x17 / 255)
    static let darkCard = Color(red: 0x29 / 255, green: 0x24 / 255, blue: 0x20 / 255)
}

/// The dominant colour of an app icon, for the per-app tinted
/// pills. CIAverageColor over the icon's CENTRE (its corners are
/// dark or transparent and drag a whole-icon average into mud),
/// then saturation/lightness FLOORS keep the tint vivid at pill
/// size; any failure falls back to the clay accent. Cached per
/// bundle ID — icons don't change under a running process.
enum RafiSignIconTint {
    private static let cache = NSCache<NSString, UIColor>()

    static func color(for app: LCAppModel) -> Color {
        guard let bundleID = app.appInfo.bundleIdentifier() else { return RafiSignPalette.clay }
        if let cached = cache.object(forKey: bundleID as NSString) { return Color(cached) }
        guard let icon = app.appInfo.iconIsDarkIcon(false),
              let cg = icon.cgImage else { return RafiSignPalette.clay }
        let ci = CIImage(cgImage: cg)
        // 2.6.1: average the centre 60% of the icon. 2.6.0
        // averaged the full extent, corners included, and the
        // YouTube guest — a red glyph on a dark surround —
        // averaged to a dark red-brown; its «افتح» pill rendered
        // as dirt on the row (device-proven, 2026-12-06).
        let extent = ci.extent.insetBy(dx: ci.extent.width * 0.2, dy: ci.extent.height * 0.2)
        guard let filter = CIFilter(name: "CIAverageColor",
                                    parameters: [kCIInputImageKey: ci,
                                                 kCIInputExtentKey: CIVector(cgRect: extent)]),
              let average = filter.outputImage else {
            return RafiSignPalette.clay
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(average, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                blue: CGFloat(pixel[2]) / 255, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        // A near-grey icon averages to a muddy tint that reads as
        // dirt on the pill — the accent serves it better.
        guard sat > 0.12 else { return RafiSignPalette.clay }
        // 2.6.1: vivid floors. A tint earns its place on the pill
        // only if it reads as a COLOUR at pill size, on the dark
        // card and the ivory one alike — saturation and lightness
        // are floored (Zeus's per-app pills are vivid for the
        // same reason), where 2.6.0's band still let dark icons
        // land at brightness 0.35.
        let clamped = UIColor(hue: hue, saturation: min(max(sat, 0.65), 0.90),
                              brightness: min(max(bri, 0.58), 0.75), alpha: 1)
        cache.setObject(clamped, forKey: bundleID as NSString)
        return Color(clamped)
    }
}

struct RafiSignHomeView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var entries: [RafiSignCatalogEntry] = []
    @State private var catalogLoaded = false
    @State private var featuredIndex = 0

    private var guests: [LCAppModel] { sharedModel.apps }
    private var installedBundleIDs: Set<String> { Set(guests.compactMap { $0.appInfo.bundleIdentifier() }) }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // ① the oversized title.
                    Text("الرئيسية")
                        .font(.system(size: 34, weight: .bold))
                        .padding(.top, 6)

                    RafiSignStatusHeader()

                    featuredCarousel

                    if !guests.isEmpty {
                        sectionTitle("تطبيقاتك")
                        VStack(spacing: 10) {
                            ForEach(Array(guests.enumerated()), id: \.offset) { _, app in
                                guestRow(app)
                            }
                        }
                    }

                    RafiSignRealAppsSection()

                    // 2.6.1: the section renders only once the
                    // load cycle below has completed — never from
                    // a half-loaded state (see catalogLoaded).
                    let fresh = freshCatalogEntries
                    if catalogLoaded, !fresh.isEmpty {
                        sectionTitle("من الكتالوج")
                        VStack(spacing: 10) {
                            ForEach(fresh) { entry in
                                catalogRow(entry)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(colorScheme == .dark ? RafiSignPalette.darkSurface : RafiSignPalette.ivory)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("RafiSign")
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .task {
            entries = RafiSignCatalog.entries()
            await RafiSignCatalog.refreshFromRemote()
            entries = RafiSignCatalog.entries()
            // 2.6.1: only now may the catalog section render.
            // In 2.6.0 the section painted from whatever state
            // the first synchronous read produced, and on a
            // device whose cached catalog generation is stranded
            // by the stamp gate (see resolvedEntries) that state
            // read as a wall of «مو متاح هسه».
            catalogLoaded = true
        }
    }

    /// The records the catalog surfaces on this page render
    /// from: the loaded entries, floored by the catalog bundled
    /// in THIS build. `RafiSignCatalog.entries()` resolves
    /// through a winner-take-all stamp gate (cache vs bundle vs
    /// remote); a cached generation whose stamp outranks both
    /// the bundle and the current remote file strands the
    /// device on its records indefinitely — the remote file is
    /// then rejected as "older" on every fetch, forever. In
    /// the stranded generation Rafi's device carried
    /// (2026-12-06), Erosion's record held no direct IPA while
    /// the published catalog — and this build's own bundle —
    /// carries it as installable; the row fell through every
    /// availability branch to a blanket «مو متاح هسه». The
    /// floor: where the bundled record for an entry is directly
    /// installable and the loaded record is not, the bundled
    /// record wins on this page. The loaded record otherwise
    /// stands (it may be newer than the bundle), and
    /// bundle-only entries append in bundle order.
    private var resolvedEntries: [RafiSignCatalogEntry] {
        let bundled = RafiSignCatalog.bundledEntries()
        if bundled.isEmpty { return entries }
        let bundledByID = Dictionary(bundled.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var resolved: [RafiSignCatalogEntry] = []
        for entry in entries {
            seen.insert(entry.id)
            if let floor = bundledByID[entry.id], floor.isDirectlyInstallable, !entry.isDirectlyInstallable {
                resolved.append(floor)
            } else {
                resolved.append(entry)
            }
        }
        for entry in bundled where !seen.contains(entry.id) {
            resolved.append(entry)
        }
        return resolved
    }

    // MARK: Featured carousel (②③)

    /// Featured = up to three installed guests (their icons are
    /// the art), then installable catalog picks. An empty device
    /// features the catalog alone; a full one leads with what the
    /// user actually opens.
    private var featuredGuests: [LCAppModel] { Array(guests.prefix(3)) }
    private var featuredCatalog: [RafiSignCatalogEntry] {
        Array(resolvedEntries.filter { $0.isDirectlyInstallable && !(($0.bundleID.map { installedBundleIDs.contains($0) }) ?? false) }.prefix(3))
    }

    @ViewBuilder
    private var featuredCarousel: some View {
        let guestCount = featuredGuests.count
        let total = guestCount + featuredCatalog.count
        if total > 0 {
            TabView(selection: $featuredIndex) {
                ForEach(Array(featuredGuests.enumerated()), id: \.offset) { i, app in
                    featuredGuestCard(app).tag(i)
                }
                ForEach(Array(featuredCatalog.enumerated()), id: \.offset) { j, entry in
                    featuredCatalogCard(entry).tag(guestCount + j)
                }
            }
            .frame(height: 208)
            .tabViewStyle(.page(indexDisplayMode: total > 1 ? .always : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .never))
        }
    }

    /// ② the featured card (2.6.1 redesign): a designed
    /// surface, not the icon stretched across the card. 2.6.0
    /// blew the guest's icon up full-bleed as the art — a
    /// mostly-red icon became a giant blurry logo wall
    /// (device-proven on the YouTube guest, 2026-12-06). Now:
    /// the palm→clay gradient, the icon at a sane size inside
    /// a rounded tile in the art area, and the same dark info
    /// bar carrying icon + name + one-liner + the filled
    /// «افتح» pill. No full-bleed icon anywhere in the carousel.
    private func featuredGuestCard(_ app: LCAppModel) -> some View {
        let icon = app.appInfo.iconIsDarkIcon(colorScheme == .dark)
        return ZStack {
            LinearGradient(colors: [RafiSignPalette.palm, RafiSignPalette.clay],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 0) {
                HStack {
                    if let icon {
                        ZStack {
                            RoundedRectangle(cornerRadius: 22)
                                .fill(Color.white.opacity(0.16))
                            IconImageView(icon: icon)
                                .frame(width: 74, height: 74)
                        }
                        .frame(width: 88, height: 88)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .frame(maxHeight: .infinity, alignment: .center)
                HStack(spacing: 10) {
                    if let icon {
                        IconImageView(icon: icon).frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.appInfo.displayName() ?? "")
                            .font(.headline).foregroundStyle(.white)
                            .lineLimit(1)
                        Text(guestOneLiner(app))
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("افتح") {
                        Task { try? await app.runApp() }
                    }
                    .font(.subheadline.bold())
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(RafiSignPalette.palm)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                }
                .padding(12)
                .background(Color.black.opacity(0.55))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    /// The catalog featured card, same design language as the
    /// guest card (2.6.1): gradient + a rounded tile in the art
    /// area + the dark info bar. Catalog entries carry no icon
    /// asset, so the tile holds the entry's first letter at a
    /// sane size — 2.6.0 rendered that letter at 120pt as a
    /// translucent watermark glyph smeared across the card
    /// (the giant «و» on the Watusi card, device-proven).
    private func featuredCatalogCard(_ entry: RafiSignCatalogEntry) -> some View {
        ZStack {
            LinearGradient(colors: [RafiSignPalette.palm, RafiSignPalette.clay],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 0) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 22)
                            .fill(Color.white.opacity(0.16))
                        Text(String(entry.nameAr.prefix(1)))
                            .font(.system(size: 38, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 88, height: 88)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .frame(maxHeight: .infinity, alignment: .center)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.nameAr)
                            .font(.headline).foregroundStyle(.white)
                            .lineLimit(1)
                        Text(entry.descAr.isEmpty ? "من كتالوج رافي" : entry.descAr)
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Spacer()
                    if let urlString = entry.ipaURL, let url = URL(string: urlString) {
                        Button("احصل") { installFromCatalog(entry, url: url) }
                            .font(.subheadline.bold())
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(RafiSignPalette.clay)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                }
                .padding(12)
                .background(Color.black.opacity(0.55))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    // MARK: Rows (④)

    private func guestOneLiner(_ app: LCAppModel) -> String {
        if let expiry = RafiSignProfileExpiry.expiry(for: app) {
            let days = expiry.timeIntervalSinceNow / 86400
            return "النسخة \(app.appInfo.version() ?? "") — باقي للشهادة \(String(format: "%.1f", days)) يوم"
        }
        return "النسخة \(app.appInfo.version() ?? "")"
    }

    private func guestRow(_ app: LCAppModel) -> some View {
        let tint = RafiSignIconTint.color(for: app)
        return HStack(spacing: 12) {
            IconImageView(icon: app.appInfo.iconIsDarkIcon(colorScheme == .dark))
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.appInfo.displayName() ?? "")
                    .font(.headline).lineLimit(1)
                Text(guestOneLiner(app))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            // ④ the per-app tinted pill: the guest's own icon
            // colour on its translucent tint.
            Button("افتح") {
                Task { try? await app.runApp() }
            }
            .font(.subheadline.bold())
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(tint.opacity(0.18))
            .foregroundStyle(tint)
            .clipShape(Capsule())
        }
        .padding(12)
        .background(colorScheme == .dark ? RafiSignPalette.darkCard : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    /// Catalog rows not yet installed (installed ones live in
    /// «تطبيقاتك» above; an update for one of them surfaces here
    /// as «حدّث» through the same offer math the catalog tab uses).
    private var freshCatalogEntries: [RafiSignCatalogEntry] {
        resolvedEntries.filter { entry in
            if let id = entry.bundleID, installedBundleIDs.contains(id) {
                return entry.updateOffer() != nil
            }
            return true
        }
    }

    private func catalogRow(_ entry: RafiSignCatalogEntry) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(RafiSignPalette.palm.opacity(0.15))
                Text(String(entry.nameAr.prefix(1)))
                    .font(.title3.bold())
                    .foregroundStyle(RafiSignPalette.palm)
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.nameAr).font(.headline).lineLimit(1)
                    Text(entry.version).font(.caption).foregroundStyle(.secondary)
                }
                Text(entry.descAr)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if entry.isUntestedGuest {
                    Text("ما جرّبناه عندنا")
                        .font(.caption2).foregroundStyle(.orange)
                }
                if entry.riskFlag == "account-ban" {
                    Text("تحذير: ممكن يعرّض حسابك للحظر")
                        .font(.caption2).foregroundStyle(.red)
                }
            }
            Spacer()
            catalogPill(entry)
        }
        .padding(12)
        .background(colorScheme == .dark ? RafiSignPalette.darkCard : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    /// The pill renders the SHARED verdict —
    /// `RafiSignCatalogEntry.catalogAction()`, the catalog
    /// tab's own branch table living in the model — so this
    /// feed and the catalog tab can never disagree about the
    /// same record. 2.6.0 kept a private copy of the table
    /// here; the copy is gone.
    @ViewBuilder
    private func catalogPill(_ entry: RafiSignCatalogEntry) -> some View {
        switch entry.catalogAction() {
        case .update(let offer):
            Button("حدّث") {
                RafiSignUpdates.installOffer(offer, apps: sharedModel.apps + sharedModel.hiddenApps)
            }
            .font(.subheadline.bold())
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(RafiSignPalette.clay.opacity(0.18))
            .foregroundStyle(RafiSignPalette.clay)
            .clipShape(Capsule())
        case .install(let url):
            Button("احصل") { installFromCatalog(entry, url: url) }
                .font(.subheadline.bold())
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background(RafiSignPalette.clay.opacity(0.18))
                .foregroundStyle(RafiSignPalette.clay)
                .clipShape(Capsule())
        case .blockedGuest:
            Text("ما ينفتح داخل رافي ساين")
                .font(.caption2).foregroundStyle(.secondary)
        case .fromSource:
            Text("من مصدره")
                .font(.caption2).foregroundStyle(.secondary)
        case .buildRequired:
            Text("يحتاج بناء خاص")
                .font(.caption2).foregroundStyle(.secondary)
        case .unavailable:
            Text("مو متاح هسه")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// The catalog tab's install route, verbatim — one flow, two
    /// faces: the token-bound pending context, the install deep
    /// link, the Apps tab (where the install sheet lives), and the
    /// same J1 first-install card offer before it.
    private func installFromCatalog(_ entry: RafiSignCatalogEntry, url: URL) {
        let proceed = {
            let context = RafiSignPendingInstall.Context(
                kind: .catalog, sourceURL: entry.sourceURL,
                catalogEntryID: entry.id,
                accountBanFlag: entry.riskFlag == "account-ban",
                origin: .catalog, deepLinkBound: true)
            RafiSignPendingInstall.set(context)
            var components = URLComponents()
            components.scheme = "livecontainer"
            components.host = "install"
            components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString),
                                     URLQueryItem(name: "ctx", value: context.token)]
            if let deepLink = components.url {
                sharedModel.deepLink = deepLink
                sharedModel.selectedTab = .apps
            }
        }
        if !RafiSignJITPresenter.shared.offer(.j1Catalog, onDismiss: proceed) {
            proceed()
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.title3.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - ⑤ Friends Mode chrome (2.6.1)
//
// 2.6.0's floating capsule tab bar lived here, with the
// `rafiSignTabBarHidden` toolbar modifier that was supposed to
// hide the system bar in its favour. The hide never fired
// (see LCTabView), the device showed both bars, and 2.6.1
// removed the pair: the native tab bar is the only bar, palm-
// tinted in Friends Mode. Nothing of the floating bar remains.
