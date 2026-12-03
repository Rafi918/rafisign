import Combine
import Foundation
import LocalAuthentication

@MainActor
final class ShareExtensionViewModel: ObservableObject {
    @Published var payload = SharePayload()
    @Published var visibleApps: [ShareApp] = []
    @Published var hiddenApps: [ShareApp] = []
    @Published var recommendedBundleIDs: [String] = []
    /// App ids matched by the scheme fallback (§4.5.4) for non-http(s)
    /// shared links, in allApps order.
    @Published var schemeMatchedAppIDs: [String] = []
    /// The picker's «دائماً» (always) intent, as app ids: on launch, a
    /// selected app is written to RafiSignLinkDefaults for the current
    /// payload's key (§4.5.2).
    @Published var alwaysOpenSelections: Set<String> = []
    @Published var hiddenUnlocked = false
    @Published var isLaunching = false
    @Published var errorMessage: String?

    var allApps: [ShareApp] = []
    var sharedDefaults: UserDefaults?
    var privateDocURL: URL?
    var privateDocAccessing = false
    var appGroupRootURL: URL?
    weak var currentContext: NSExtensionContext?

    init() {
        sharedDefaults = UserDefaults(suiteName: LCSharedUtils.appGroupID())
        appGroupRootURL = LCSharedUtils.appGroupPath()?.appendingPathComponent("LiveContainer")
        privateDocURL = Self.resolvePrivateDocURL(sharedDefaults: sharedDefaults)
        privateDocAccessing = privateDocURL != nil
        reloadApps()
    }

    deinit {
        if privateDocAccessing {
            privateDocURL?.stopAccessingSecurityScopedResource()
        }
    }

    func loadPayload(from context: NSExtensionContext?) {
        if let context {
            currentContext = context
        }
        Task {
            do {
                let loaded = try await SharePayload.load(from: context)
                await MainActor.run {
                    self.payload.kind = loaded
                }
                if let url = await MainActor.run(body: { self.payload.sharedURL }) {
                    await refreshRecommendation(for: url)
                } else {
                    await MainActor.run {
                        self.recommendedBundleIDs = []
                        self.schemeMatchedAppIDs = []
                        self.alwaysOpenSelections = []
                    }
                }
            } catch {
                await MainActor.run {
                    self.payload.kind = .failed(error.localizedDescription)
                }
            }
        }
    }

    func cancelRequest() {
        currentContext?.cancelRequest(withError: ShareExtensionError("Cancelled"))
    }

    func unlockHiddenApps() async {
        do {
            guard try await Self.authenticateUser() else {
                return
            }
            hiddenUnlocked = true
            rebuildVisibleApps()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func recommendedApps() -> [ShareApp] {
        let candidates = hiddenUnlocked ? visibleApps + hiddenApps : visibleApps
        var result: [ShareApp] = []

        if !recommendedBundleIDs.isEmpty {
            var rank: [String: Int] = [:]
            for bundleID in recommendedBundleIDs {
                let normalizedID = bundleID.lowercased()
                if rank[normalizedID] == nil {
                    rank[normalizedID] = rank.count
                }
            }
            result = candidates
                .filter { rank[$0.bundleIdentifier.lowercased()] != nil }
                .sorted { (rank[$0.bundleIdentifier.lowercased()] ?? Int.max) < (rank[$1.bundleIdentifier.lowercased()] ?? Int.max) }
        }

        // Scheme fallback matches (§4.5.4) rank after AASA matches.
        if !schemeMatchedAppIDs.isEmpty {
            let matched = candidates.filter { app in
                schemeMatchedAppIDs.contains(app.id) && !result.contains(where: { $0.id == app.id })
            }
            result.append(contentsOf: matched)
        }
        return result
    }

    func suggestedApps() -> [ShareApp] {
        // Wave C retirement: the built-in SideStore is never a
        // launchable tile in this picker (Rafi's order-1 — nothing
        // surfaces the embedded installer's UI). The old code
        // appended it here whenever the install action showed.
        recommendedApps()
    }

    func regularApps() -> [ShareApp] {
        visibleApps.filter { !$0.isBuiltInSideStore }
    }

    func hiddenRegularApps() -> [ShareApp] {
        hiddenApps.filter { !$0.isBuiltInSideStore }
    }

    func shouldShowHiddenUnlockButton() -> Bool {
        !hiddenUnlocked && !hiddenApps.isEmpty && !(sharedDefaults?.bool(forKey: "LCStrictHiding") ?? false)
    }

    private func refreshRecommendation(for url: URL) async {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            schemeMatchedAppIDs = []
            guard let host = url.host?.lowercased() else {
                recommendedBundleIDs = []
                return
            }
            // Link routing v1 fast path (§4.5.3): a stored default for
            // this host whose guest is still installed, still has the
            // recorded container, and needs no auth/JIT launches
            // immediately — no picker, no further choices. The launch
            // itself (buildLaunchURL + LCLaunchExtension* handoff) is
            // the unchanged existing path.
            if let sharedDefaults,
               let entry = RafiSignLinkDefaults.entry(forHost: host, in: sharedDefaults),
               let target = validatedDefaultTarget(entry) {
                await launch(app: target.app, container: target.container, context: currentContext)
                return
            }
            let bundleIDs = await AssociatedDomainResolver.bundleIDs(for: host)
            recommendedBundleIDs = bundleIDs
            // AASA equivalence (§4.5.3): a default stored under another
            // host applies here when this host's AASA names the
            // default's bundleID (youtu.be ≡ youtube.com).
            if let sharedDefaults,
               let match = RafiSignLinkDefaults.entry(matchingBundleIDs: bundleIDs, in: sharedDefaults),
               let target = validatedDefaultTarget(match.entry) {
                await launch(app: target.app, container: target.container, context: currentContext)
                return
            }
            preselectAlwaysOpen(for: url)
            return
        }

        // Scheme fallback (§4.5.4): a non-http(s) shared link matches
        // guests by the URL schemes they declare, and a stored
        // "scheme:<scheme>" default launches the same way.
        recommendedBundleIDs = []
        guard !scheme.isEmpty else {
            schemeMatchedAppIDs = []
            return
        }
        if let sharedDefaults,
           let entry = RafiSignLinkDefaults.entry(forScheme: scheme, in: sharedDefaults),
           let target = validatedDefaultTarget(entry),
           target.app.urlSchemes.contains(where: { $0.lowercased() == scheme }) {
            await launch(app: target.app, container: target.container, context: currentContext)
            return
        }
        schemeMatchedAppIDs = schemeMatchedApps(forScheme: scheme).map(\.id)
        preselectAlwaysOpen(for: url)
    }

    /// A stored default may drive the fast path only while it still
    /// names a real, directly launchable guest: installed under the
    /// recorded bundle path, same bundleID, recorded container still
    /// present, and not hidden, locked or JIT-needed — those fall back
    /// to the picker/auth flow, never a silent launch (§4.5.3).
    private func validatedDefaultTarget(_ entry: RafiSignLinkDefaults.Entry) -> (app: ShareApp, container: ShareContainer)? {
        guard let app = allApps.first(where: { $0.relativeBundlePath == entry.relativeBundlePath }),
              !app.isBuiltInSideStore,
              app.bundleIdentifier.lowercased() == entry.bundleID.lowercased(),
              !app.isHidden, !app.isLocked, !app.isJITNeeded,
              let container = app.containers.first(where: { $0.folderName == entry.containerFolderName }) else {
            return nil
        }
        return (app, container)
    }

    private func schemeMatchedApps(forScheme scheme: String) -> [ShareApp] {
        let lowered = scheme.lowercased()
        let candidates = hiddenUnlocked ? visibleApps + hiddenApps : visibleApps
        return candidates.filter { app in
            !app.isBuiltInSideStore && app.urlSchemes.contains { $0.lowercased() == lowered }
        }
    }

    /// Pre-checks the «دائماً» toggle for the app a stored default
    /// already names (exact key first, then the AASA-equivalence scan),
    /// so the picker shows the remembered choice instead of hiding it.
    private func preselectAlwaysOpen(for url: URL) {
        alwaysOpenSelections = []
        guard let sharedDefaults, let key = RafiSignLinkDefaults.key(for: url) else {
            return
        }
        if let entry = RafiSignLinkDefaults.entry(forKey: key, in: sharedDefaults),
           let app = allApps.first(where: { $0.relativeBundlePath == entry.relativeBundlePath }) {
            alwaysOpenSelections.insert(app.id)
            return
        }
        if let match = RafiSignLinkDefaults.entry(matchingBundleIDs: recommendedBundleIDs, in: sharedDefaults),
           let app = allApps.first(where: { $0.relativeBundlePath == match.entry.relativeBundlePath }) {
            alwaysOpenSelections.insert(app.id)
        }
    }

    func isAlwaysOpenSelected(_ app: ShareApp) -> Bool {
        alwaysOpenSelections.contains(app.id)
    }

    func setAlwaysOpenSelected(_ selected: Bool, for app: ShareApp) {
        if selected {
            alwaysOpenSelections.insert(app.id)
        } else {
            alwaysOpenSelections.remove(app.id)
        }
    }

    /// Write path (§4.5.2): launching an app whose «دائماً» toggle is
    /// on stores it as the default for the payload's key, with the
    /// container actually launched. URL payloads only — a shared file
    /// is not a link and never creates a default.
    private func storeLinkDefaultIfRequested(app: ShareApp, container: ShareContainer) {
        guard alwaysOpenSelections.contains(app.id),
              let url = payload.sharedURL,
              let key = RafiSignLinkDefaults.key(for: url),
              let sharedDefaults else {
            return
        }
        RafiSignLinkDefaults.set(
            RafiSignLinkDefaults.Entry(
                relativeBundlePath: app.relativeBundlePath,
                containerFolderName: container.folderName,
                bundleID: app.bundleIdentifier
            ),
            forKey: key,
            in: sharedDefaults
        )
    }

    static func authenticateUser() async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if let error = error as? LAError, error.code == .passcodeNotSet {
                return true
            }
            if let error {
                throw error
            }
            return false
        }

        return try await withCheckedThrowingContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "lc.utils.requireAuthentication".loc) { success, evaluationError in
                if let evaluationError = evaluationError as? LAError, evaluationError.code == .userCancel || evaluationError.code == .appCancel {
                    continuation.resume(returning: false)
                } else if let evaluationError {
                    continuation.resume(throwing: evaluationError)
                } else {
                    continuation.resume(returning: success)
                }
            }
        }
    }
    
    func reloadApps() {
        var apps: [ShareApp] = []
        if let privateDocURL {
            apps.append(contentsOf: loadApps(root: privateDocURL, isShared: false))
        }
        if let appGroupRootURL {
            apps.append(contentsOf: loadApps(root: appGroupRootURL, isShared: true))
        }
        if let builtInSideStore = loadBuiltInSideStoreApp() {
            apps.append(builtInSideStore)
        }

        allApps = apps
        rebuildVisibleApps()
    }

    func rebuildVisibleApps() {
        let sorted = sortApps(allApps)
        visibleApps = sorted.filter { !$0.isHidden }
        hiddenApps = sorted.filter { $0.isHidden }
    }

    private func sortApps(_ apps: [ShareApp]) -> [ShareApp] {
        let regularApps = apps.filter { !$0.isBuiltInSideStore }
        let sideStoreApps = apps.filter { $0.isBuiltInSideStore }
        let sortType = sharedDefaults?.string(forKey: "LCAppSortType") ?? "default"
        let sorted: [ShareApp]

        switch sortType {
        case "alphabetical":
            sorted = regularApps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case "reverse_alphabetical":
            sorted = regularApps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedDescending }
        case "last_launched":
            let dated = regularApps.compactMap { app -> (ShareApp, Date)? in
                guard let lastLaunched = app.lastLaunched else {
                    return nil
                }
                return (app, lastLaunched)
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
            let undated = regularApps.filter { $0.lastLaunched == nil }
            sorted = dated + undated
        case "installationDate":
            let dated = regularApps.compactMap { app -> (ShareApp, Date)? in
                guard let installationDate = app.installationDate else {
                    return nil
                }
                return (app, installationDate)
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
            let undated = regularApps.filter { $0.installationDate == nil }
            sorted = dated + undated
        case "custom":
            sorted = sortByCustomOrder(regularApps)
        default:
            sorted = regularApps
        }

        return sorted + sideStoreApps
    }

    private func sortByCustomOrder(_ apps: [ShareApp]) -> [ShareApp] {
        guard let customSortOrder = sharedDefaults?.array(forKey: "LCCustomSortOrder") as? [String],
              !customSortOrder.isEmpty else {
            return apps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }

        var sortedApps: [ShareApp] = []
        var remainingApps = apps
        for uniqueID in customSortOrder {
            if let index = remainingApps.firstIndex(where: { uniqueID == uniqueIdentifier(for: $0) }) {
                sortedApps.append(remainingApps.remove(at: index))
            }
        }

        remainingApps.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        sortedApps.append(contentsOf: remainingApps)
        return sortedApps
    }

    private func uniqueIdentifier(for app: ShareApp) -> String {
        "\(app.bundleIdentifier):\(app.relativeBundlePath)"
    }

    private func loadApps(root: URL, isShared: Bool) -> [ShareApp] {
        let applicationsURL = root.appendingPathComponent("Applications")
        guard let appDirs = try? FileManager.default.contentsOfDirectory(at: applicationsURL, includingPropertiesForKeys: nil) else {
            return []
        }

        return appDirs.compactMap { appURL in
            guard appURL.pathExtension == "app" else {
                return nil
            }
            return loadApp(appURL: appURL, root: root, isShared: isShared)
        }
    }

    private func loadApp(appURL: URL, root: URL, isShared: Bool) -> ShareApp? {
        guard
            let infoPlist = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")) as? [String: Any]
        else {
            return nil
        }
        let appInfo = (NSDictionary(contentsOf: appURL.appendingPathComponent("LCAppInfo.plist")) as? [String: Any]) ?? [:]
        let relativeBundlePath = appURL.lastPathComponent
        let displayName = (infoPlist["CFBundleDisplayName"] as? String)
            ?? (infoPlist["CFBundleName"] as? String)
            ?? (infoPlist["CFBundleExecutable"] as? String)
            ?? relativeBundlePath
        let bundleIdentifier: String
        if appInfo["doUseLCBundleId"] as? Bool == true, let original = appInfo["LCOrignalBundleIdentifier"] as? String {
            bundleIdentifier = original
        } else {
            bundleIdentifier = (infoPlist["CFBundleIdentifier"] as? String) ?? "Unknown"
        }

        let containers = loadContainers(appInfo: appInfo, root: root, isShared: isShared)
        let usableContainers = containers.isEmpty ? fallbackContainers(appInfo: appInfo, root: root, isShared: isShared) : containers
        guard !usableContainers.isEmpty else {
            return nil
        }

        // Declared URL schemes, read from the same Info.plist
        // LCAppInfo.urlSchemes() reads on the host side.
        let urlSchemes = (infoPlist["CFBundleURLTypes"] as? [[String: Any]] ?? [])
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }

        return ShareApp(
            id: "\(isShared ? "shared" : "private")|\(relativeBundlePath)",
            relativeBundlePath: relativeBundlePath,
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            isShared: isShared,
            isHidden: appInfo["isHidden"] as? Bool ?? false,
            isLocked: appInfo["isLocked"] as? Bool ?? false,
            isJITNeeded: appInfo["isJITNeeded"] as? Bool ?? false,
            urlSchemes: urlSchemes,
            containers: usableContainers,
            iconURL: iconURL(for: appURL),
            lastLaunched: appInfo["lastLaunched"] as? Date,
            installationDate: appInfo["installationDate"] as? Date,
            isBuiltInSideStore: false
        )
    }

    private func loadBuiltInSideStoreApp() -> ShareApp? {
        let sideStoreFrameworkURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Frameworks/SideStoreApp.framework")
        guard FileManager.default.fileExists(atPath: sideStoreFrameworkURL.path) else {
            return nil
        }

        let container = ShareContainer(
            id: "builtinSideStore",
            folderName: "builtinSideStore",
            name: "SideStore",
            isShared: false,
        )

        return ShareApp(
            id: "builtinSideStore",
            relativeBundlePath: "builtinSideStore",
            displayName: "SideStore",
            bundleIdentifier: "builtinSideStore",
            isShared: false,
            isHidden: false,
            isLocked: false,
            isJITNeeded: false,
            urlSchemes: [],
            containers: [container],
            iconURL: builtInSideStoreIconURL(),
            lastLaunched: nil,
            installationDate: nil,
            isBuiltInSideStore: true
        )
    }

    private func builtInSideStoreIconURL() -> URL? {
        guard let privateDocURL else {
            return nil
        }
        let iconCacheURL = privateDocURL
            .appendingPathComponent("SideStore/Library/Caches", isDirectory: true)
            .appendingPathComponent("BuiltInSideStoreIconCache", isDirectory: true)
        return preferredIconURL(in: iconCacheURL)
    }

    private func iconURL(for appURL: URL) -> URL? {
        preferredIconURL(in: appURL)
    }

    private func preferredIconURL(in directory: URL) -> URL? {
        let lightIconURL = directory.appendingPathComponent("LCAppIconLight.png")
        let darkIconURL = directory.appendingPathComponent("LCAppIconDark.png")

        let preferredIconURL: URL
        let fallbackIconURL: URL
        if #available(iOS 18.0, *), sharedDefaults?.bool(forKey: "darkModeIcon") == true {
            preferredIconURL = darkIconURL
            fallbackIconURL = lightIconURL
        } else {
            preferredIconURL = lightIconURL
            fallbackIconURL = darkIconURL
        }

        if FileManager.default.fileExists(atPath: preferredIconURL.path) {
            return preferredIconURL
        }
        if FileManager.default.fileExists(atPath: fallbackIconURL.path) {
            return fallbackIconURL
        }
        return nil
    }

    private func loadContainers(appInfo: [String: Any], root: URL, isShared: Bool) -> [ShareContainer] {
        guard let containerInfo = appInfo["LCContainers"] as? [[String: Any]] else {
            return []
        }
        return containerInfo.compactMap { dict in
            guard let folderName = dict["folderName"] as? String else {
                return nil
            }
            let name = (dict["name"] as? String) ?? folderName
            return ShareContainer(
                id: "\(isShared ? "shared" : "private")|\(folderName)",
                folderName: folderName,
                name: name,
                isShared: isShared,
            )
        }
    }

    private func fallbackContainers(appInfo: [String: Any], root: URL, isShared: Bool) -> [ShareContainer] {
        guard let folderName = appInfo["LCDataUUID"] as? String else {
            return []
        }
        return [
            ShareContainer(
                id: "\(isShared ? "shared" : "private")|\(folderName)",
                folderName: folderName,
                name: folderName,
                isShared: isShared,
            )
        ]
    }
    
    func launch(app: ShareApp, context: NSExtensionContext?) async {
        guard let container = app.primaryContainer else {
            errorMessage = "lc.shareExtension.error.noContainer".loc
            return
        }
        await launch(app: app, container: container, context: context)
    }

    func launch(app: ShareApp, container: ShareContainer, context: NSExtensionContext?) async {
        if isLaunching {
            return
        }
        isLaunching = true
        defer { isLaunching = false }

        do {
            if (app.isLocked || app.isHidden) && !hiddenUnlocked {
                guard try await Self.authenticateUser() else {
                    return
                }
            }

            storeLinkDefaultIfRequested(app: app, container: container)

            if app.isBuiltInSideStore {
                try launchBuiltInSideStore(context: context)
                return
            }

            let item = ShareLaunchItem(app: app, container: container)
            let launchURLString = try preparePayloadForLaunch()
            guard let launchURL = buildLaunchURL(for: item, launchURLString: launchURLString) else {
                throw ShareExtensionError("Unable to build launch URL.")
            }

            LCShareExtensionLauncher.openURL(fromShareExtension: launchURL)
            (context ?? currentContext)?.completeRequest(returningItems: nil, completionHandler: nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func shouldShowInstallAction() -> Bool {
        guard case .file(let fileURL) = payload.kind else {
            return false
        }
        let ext = fileURL.pathExtension.lowercased()
        return ext == "ipa" || ext == "tipa"
    }

    func installSharedFileInLiveContainer(context: NSExtensionContext?) async {
        if isLaunching {
            return
        }
        guard case .file(let fileURL) = payload.kind else {
            return
        }
        isLaunching = true
        defer { isLaunching = false }

        do {
            try storeBookmark(for: fileURL)
            guard var components = URLComponents(string: "livecontainer://install") else {
                throw ShareExtensionError("Unable to build install URL.")
            }
            components.queryItems = [
                URLQueryItem(name: "url", value: fileURL.absoluteString)
            ]
            guard let installURL = components.url else {
                throw ShareExtensionError("Unable to build install URL.")
            }

            LCShareExtensionLauncher.openURL(fromShareExtension: installURL)
            (context ?? currentContext)?.completeRequest(returningItems: nil, completionHandler: nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func preparePayloadForLaunch() throws -> String? {
        switch payload.kind {
        case .url(let url):
            return url.absoluteString
        case .file(let fileURL):
            try storeBookmark(for: fileURL)
            return fileURL.absoluteString
        case .empty:
            return nil
        case .loading:
            throw ShareExtensionError("The shared item is still loading.")
        case .failed(let message):
            throw ShareExtensionError(message)
        }
    }

    private func launchBuiltInSideStore(context: NSExtensionContext?) throws {
        let launchURLString = try preparePayloadForLaunch()

        sharedDefaults?.set("livecontainer", forKey: "LCLaunchExtensionScheme")
        sharedDefaults?.set("builtinSideStore", forKey: "LCLaunchExtensionBundleID")
        if let launchURLString {
            sharedDefaults?.set(launchURLString, forKey: "LCLaunchExtensionLaunchURL")
        }
        sharedDefaults?.set(Date(), forKey: "LCLaunchExtensionLaunchDate")

        guard var components = URLComponents(string: "livecontainer://livecontainer-launch") else {
            throw ShareExtensionError("Unable to build SideStore launch URL.")
        }
        var queryItems = [
            URLQueryItem(name: "bundle-name", value: "builtinSideStore")
        ]
        if let launchURLString {
            queryItems.append(URLQueryItem(name: "open-url", value: Data(launchURLString.utf8).base64EncodedString()))
        }
        components.queryItems = queryItems
        guard let launchURL = components.url else {
            throw ShareExtensionError("Unable to build SideStore launch URL.")
        }

        LCShareExtensionLauncher.openURL(fromShareExtension: launchURL)
        (context ?? currentContext)?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func storeBookmark(for fileURL: URL) throws {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let bookmark = try fileURL.bookmarkData(
            options: URL.BookmarkCreationOptions(rawValue: 1 << 11),
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        sharedDefaults?.set(bookmark, forKey: "LCLaunchExtensionFileBookmark")
    }

    private func buildLaunchURL(for item: ShareLaunchItem, launchURLString: String?) -> URL? {
        var schemeToLaunch = "livecontainer"
        var newLaunch = false

        if var runningLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: item.container.folderName) {
            if runningLC.hasSuffix("liveprocess") {
                runningLC = (runningLC as NSString).deletingPathExtension
            }
            schemeToLaunch = runningLC
        } else {
            newLaunch = true
            schemeToLaunch = item.app.isShared ? (firstFreeInstalledLC() ?? "livecontainer") : "livecontainer"
        }

        if newLaunch && !item.app.isHidden && !item.app.isLocked && !item.app.isJITNeeded {
            sharedDefaults?.set(schemeToLaunch, forKey: "LCLaunchExtensionScheme")
            sharedDefaults?.set(item.app.relativeBundlePath, forKey: "LCLaunchExtensionBundleID")
            sharedDefaults?.set(item.container.folderName, forKey: "LCLaunchExtensionContainerName")
            if let launchURLString {
                sharedDefaults?.set(launchURLString, forKey: "LCLaunchExtensionLaunchURL")
            }
            sharedDefaults?.set(Date(), forKey: "LCLaunchExtensionLaunchDate")
        }

        var components = URLComponents()
        components.scheme = schemeToLaunch
        components.host = "livecontainer-launch"
        var queryItems = [
            URLQueryItem(name: "bundle-name", value: item.app.relativeBundlePath),
            URLQueryItem(name: "container-folder-name", value: item.container.folderName)
        ]
        if let launchURLString {
            queryItems.append(URLQueryItem(name: "open-url", value: Data(launchURLString.utf8).base64EncodedString()))
        }
        components.queryItems = queryItems
        return components.url
    }

    private func firstFreeInstalledLC() -> String? {
        for scheme in LCSharedUtils.lcUrlSchemes() {
            guard
                let url = URL(string: "\(scheme)://"),
                LCShareExtensionLauncher.canOpenURL(fromShareExtension: url)
            else {
                continue
            }
            if LCSharedUtils.isLCScheme(inUse: scheme) {
                continue
            }
            return scheme
        }
        return nil
    }
    
    static func resolvePrivateDocURL(sharedDefaults: UserDefaults?) -> URL? {
        guard let bookmarkData = sharedDefaults?.data(forKey: "LCLaunchExtensionPrivateDocBookmark") else {
            return nil
        }
        guard let url = resolveBookmarkURL(bookmarkData) else {
            sharedDefaults?.set(nil, forKey: "LCLaunchExtensionPrivateDocBookmark")
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }

    private static func resolveBookmarkURL(_ bookmarkData: Data) -> URL? {
        do {
            var isStale = false
            return try URL(resolvingBookmarkData: bookmarkData, bookmarkDataIsStale: &isStale)
        } catch {
            return nil
        }
    }
}
