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
/// pills. CIAverageColor over the icon, saturation/brightness
/// clamped into the band where white-on-translucent stays
/// readable; any failure falls back to the clay accent. Cached
/// per bundle ID — icons don't change under a running process.
enum RafiSignIconTint {
    private static let cache = NSCache<NSString, UIColor>()

    static func color(for app: LCAppModel) -> Color {
        guard let bundleID = app.appInfo.bundleIdentifier() else { return RafiSignPalette.clay }
        if let cached = cache.object(forKey: bundleID as NSString) { return Color(cached) }
        guard let icon = app.appInfo.iconIsDarkIcon(false),
              let cg = icon.cgImage else { return RafiSignPalette.clay }
        let ci = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIAverageColor",
                                    parameters: [kCIInputImageKey: ci,
                                                 kCIInputExtentKey: CIVector(cgRect: ci.extent)]),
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
        let clamped = UIColor(hue: hue, saturation: min(max(sat, 0.45), 0.85),
                              brightness: min(max(bri, 0.35), 0.62), alpha: 1)
        cache.setObject(clamped, forKey: bundleID as NSString)
        return Color(clamped)
    }
}

struct RafiSignHomeView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var entries: [RafiSignCatalogEntry] = []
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

                    let fresh = freshCatalogEntries
                    if !fresh.isEmpty {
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
        }
    }

    // MARK: Featured carousel (②③)

    /// Featured = up to three installed guests (their icons are
    /// the art), then installable catalog picks. An empty device
    /// features the catalog alone; a full one leads with what the
    /// user actually opens.
    private var featuredGuests: [LCAppModel] { Array(guests.prefix(3)) }
    private var featuredCatalog: [RafiSignCatalogEntry] {
        Array(entries.filter { $0.isDirectlyInstallable && !(($0.bundleID.map { installedBundleIDs.contains($0) }) ?? false) }.prefix(3))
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

    /// ② the featured card: the app's own icon, blown up as the
    /// art, over a dark info bar carrying icon + name + one-liner
    /// + the filled «فتح» pill.
    private func featuredGuestCard(_ app: LCAppModel) -> some View {
        let icon = app.appInfo.iconIsDarkIcon(colorScheme == .dark)
        return ZStack(alignment: .bottom) {
            RafiSignPalette.palm
            if let icon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .opacity(0.9)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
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
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private func featuredCatalogCard(_ entry: RafiSignCatalogEntry) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [RafiSignPalette.palm, RafiSignPalette.clay],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(entry.nameAr.prefix(1)))
                .font(.system(size: 120, weight: .bold))
                .foregroundStyle(.white.opacity(0.22))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, 18)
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
        entries.filter { entry in
            if let id = entry.bundleID, installedBundleIDs.contains(id) {
                return updateOffer(for: entry) != nil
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

    @ViewBuilder
    private func catalogPill(_ entry: RafiSignCatalogEntry) -> some View {
        if let offer = updateOffer(for: entry) {
            Button("حدّث") {
                RafiSignUpdates.installOffer(offer, apps: sharedModel.apps + sharedModel.hiddenApps)
            }
            .font(.subheadline.bold())
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(RafiSignPalette.clay.opacity(0.18))
            .foregroundStyle(RafiSignPalette.clay)
            .clipShape(Capsule())
        } else if entry.isDirectlyInstallable, let urlString = entry.ipaURL, let url = URL(string: urlString) {
            Button("احصل") { installFromCatalog(entry, url: url) }
                .font(.subheadline.bold())
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background(RafiSignPalette.clay.opacity(0.18))
                .foregroundStyle(RafiSignPalette.clay)
                .clipShape(Capsule())
        } else if entry.distribution == "ipa" && entry.isBlockedGuest {
            Text("ما ينفتح داخل رافي ساين")
                .font(.caption2).foregroundStyle(.secondary)
        } else if entry.distribution == "source-json" {
            Text("من مصدره")
                .font(.caption2).foregroundStyle(.secondary)
        } else if entry.distribution == "build-required" {
            Text("يحتاج بناء خاص")
                .font(.caption2).foregroundStyle(.secondary)
        } else {
            Text("مو متاح هسه")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// The same offer construction as the catalog tab's (same
    /// record, same version comparison) so the two faces can never
    /// disagree about an update.
    private func updateOffer(for entry: RafiSignCatalogEntry) -> RafiSignUpdateOffer? {
        guard let bundleID = entry.bundleID, entry.isDirectlyInstallable,
              let record = RafiSignGuestSources.record(for: bundleID), record.kind == .catalog,
              RafiSignUpdates.version(entry.version, isNewerThan: record.installedVersion),
              let urlString = entry.ipaURL, let url = URL(string: urlString) else { return nil }
        return RafiSignUpdateOffer(bundleID: bundleID, name: entry.nameAr,
                                   fromVersion: record.installedVersion, toVersion: entry.version,
                                   downloadURL: url, kind: .catalog, catalogEntryID: entry.id)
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

// MARK: - ⑤ the floating tab bar (Friends Mode chrome)

/// Zeus's floating pill bar, in our palette: a capsule floating
/// over the content, the selected tab filled palm with its label
/// showing. It binds the SAME `sharedModel.selectedTab` the
/// system bar binds — chrome only; LCTabView hides the system bar
/// in Friends Mode and shows this instead. Advanced Mode never
/// sees it.
struct RafiSignFloatingTabBar: View {
    @EnvironmentObject var sharedModel: SharedModel

    private struct Item {
        let tab: LCTabIdentifier
        let title: String
        let icon: String
    }

    private var items: [Item] {
        var list: [Item] = [
            Item(tab: .home, title: "الرئيسية", icon: "house.fill"),
            Item(tab: .apps, title: "التطبيقات", icon: "square.stack.3d.up.fill"),
        ]
        if DataManager.shared.model.multiLCStatus != 2 {
            list.append(Item(tab: .sources, title: "المصادر", icon: "books.vertical"))
        }
        list.append(Item(tab: .catalog, title: "الكتالوج", icon: "bag.fill"))
        list.append(Item(tab: .settings, title: "الإعدادات", icon: "gearshape.fill"))
        return list
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.tab) { item in
                let selected = sharedModel.selectedTab == item.tab
                Button {
                    sharedModel.selectedTab = item.tab
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon)
                        if selected {
                            Text(item.title).font(.subheadline.bold()).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, selected ? 14 : 11)
                    .padding(.vertical, 9)
                    .background(selected ? RafiSignPalette.palm : Color.clear)
                    .foregroundStyle(selected ? .white : .primary)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.20), radius: 14, y: 5)
    }
}

extension View {
    /// Hides the system tab bar when `hidden` — the Friends Mode
    /// floating bar's other half (LCTabView). The toolbar API is
    /// iOS 16+ and this module builds for iOS 15, so the hide is
    /// availability-gated; LCTabView shows the floating bar only
    /// where this gate can fire, so the two never stack.
    @ViewBuilder
    func rafiSignTabBarHidden(_ hidden: Bool) -> some View {
        if hidden, #available(iOS 16.0, *) {
            self.toolbar(.hidden, for: .tabBar)
        } else {
            self
        }
    }
}
