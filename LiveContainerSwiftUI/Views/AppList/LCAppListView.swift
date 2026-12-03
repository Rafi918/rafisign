//
//  ContentView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers

class SearchContext: ObservableObject {
    @Published var query: String = ""
    @Published var debouncedQuery: String = ""
    @Published var isTyping: Bool = false

    private var cancellables = Set<AnyCancellable>()

    init() {
        $query
            .debounce(for: .seconds(0.2), scheduler: DispatchQueue.main)
            .sink { [weak self] value in
                self?.isTyping = true
                self?.debouncedQuery = value
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self?.isTyping = false
                }
            }
            .store(in: &cancellables)
    }
}

struct LCAppListView : View, LCAppBannerDelegate, LCAppModelDelegate {
    @State var didAppear = false
    // ipa choosing stuff
    @State var choosingIPA = false
    @State var errorShow = false
    @State var errorInfo = ""
    
    // ipa installing stuff
    @State var installprogressVisible = false
    @State var installProgressPercentage : Float = 0.0
    @State var installObserver : NSKeyValueObservation?
    
    // RafiSign 2.5.0 (Wave C): the canonical install sheet owns all
    // installs now — the folder-name replace alert and the F3 card
    // are retired (absorbed into the sheet's stages 1 and 4).
    @StateObject private var installPresenter = RafiSignInstallPresenter()
    @State private var showHiddenApps = false
    // RafiSign batch 2 (pass 2c): the first-entry apps tour card.
    @State private var showAppsTour = false
    // RafiSign 2.5.1 (W7): the first-run explainer pager — offered
    // on the first plain entry BEFORE the tour (the two never
    // stack; see maybeShowExplainer/maybeShowAppsTour).
    @State private var showExplainer = false
    
    @State var webViewOpened = false
    @State var webViewURL : URL = URL(string: "about:blank")!
    @StateObject private var webViewUrlInput = InputHelper()
    
    @EnvironmentObject var downloadHelper: DownloadHelper
    @StateObject private var installUrlInput = InputHelper()
    
    @State private var jitLog = ""
    @StateObject private var jitAlert = YesNoHelper()
    
    @StateObject private var runWhenMultitaskAlert = YesNoHelper()
    
    @StateObject private var generatedIconStyleSelector = AlertHelper<GeneratedIconStyle>()
    
    @State var safariViewOpened = false
    @State var safariViewURL = URL(string: "https://google.com")!
    
    @State private var navigateTo : AnyView?
    @State private var isNavigationActive = false
    
    @State private var helpPresent = false
    
    @State private var customSortViewPresent = false
    
    @EnvironmentObject private var sharedModel : SharedModel
    @EnvironmentObject private var sharedAppSortManager : LCAppSortManager
    
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    
    @State private var isViewAppeared = false
    
    @ObservedObject var searchContext: SearchContext = SearchContext()
    var sortedApps: [LCAppModel] {
        return sharedAppSortManager.sortedApps
    }
    
    var sortedHiddenApps: [LCAppModel] {
        return sharedAppSortManager.sortedHiddenApps
    }
    
    var filteredApps: [LCAppModel] {
        // RafiSign batch 1 (F7): visual hiding filters the rendering
        // only - the models stay in sharedModel.apps untouched.
        let apps = sortedApps.filter { !RafiSignVisualHiding.isHidden(relativeBundlePath: $0.appInfo.relativeBundlePath ?? "") }
        let filtered: [LCAppModel]
        if searchContext.debouncedQuery.isEmpty {
            filtered = apps
        } else {
            filtered = apps.filter { app in
                app.appInfo.displayName().localizedCaseInsensitiveContains(searchContext.debouncedQuery) ||
                app.appInfo.bundleIdentifier()!.localizedCaseInsensitiveContains(searchContext.debouncedQuery)
            }
        }
        // RafiSign 2.5.1 (W5/A1): clones render grouped under
        // their original, whatever the sort order.
        return RafiSignClones.groupedForPresentation(filtered)
    }

    var filteredHiddenApps: [LCAppModel] {
        let apps = sortedHiddenApps
        let filtered: [LCAppModel]
        if searchContext.debouncedQuery.isEmpty || !sharedModel.isHiddenAppUnlocked {
            filtered = apps
        } else {
            filtered = apps.filter { app in
                app.appInfo.displayName().localizedCaseInsensitiveContains(searchContext.debouncedQuery) ||
                app.appInfo.bundleIdentifier()!.localizedCaseInsensitiveContains(searchContext.debouncedQuery)
            }
        }
        return RafiSignClones.groupedForPresentation(filtered)
    }

    /// W5/A1: copies inside the counted set whose original is
    /// also installed — the footer's «+N نسخة». The headline
    /// counter counts originals only.
    var presentationCloneCount: Int {
        let counted = sharedModel.isHiddenAppUnlocked ? filteredApps + filteredHiddenApps : filteredApps
        let siblings = sharedModel.apps + sharedModel.hiddenApps
        return counted.filter {
            RafiSignClones.isClone($0.appInfo) && RafiSignClones.original(of: $0.appInfo, among: siblings) != nil
        }.count
    }
    
    var body: some View {
        NavigationView {
            ScrollView {
                NavigationLink(
                    destination: navigateTo,
                    isActive: $isNavigationActive,
                    label: {
                        EmptyView()
                })
                .hidden()
                
                LazyVStack {
                    // RafiSign 2.5.1 (W7): the guides section's
                    // primary door — a quiet card at the very top of
                    // the Apps tab, above everything else, so a
                    // first-timer with a goal finds it without
                    // hunting through Settings (design §3.1).
                    RafiSignGuidesHeaderRow()
                    // RafiSign batch 1: status header (F0 slots, ladder,
                    // announcements, cap-gate card).
                    RafiSignStatusHeader()
                    // W3: until the sort manager's first publish
                    // lands, an empty render means "not yet", never
                    // "you have no apps" — while the model already
                    // holds guests the list hasn't republished, show
                    // a loading placeholder instead of a bare list.
                    if filteredApps.isEmpty, !sharedModel.apps.isEmpty,
                       !sharedAppSortManager.hasLandedFirstPublish {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("جاري تحميل التطبيقات…")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                    ForEach(filteredApps, id: \.self) { app in
                        LCAppBanner(appModel: app, delegate: self)
                    }
                    .transition(.scale)
                }
                .padding()
                .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredApps)

                VStack {
                    if LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                        if sharedModel.isHiddenAppUnlocked {
                            LazyVStack {
                                HStack {
                                    Text("lc.appList.hiddenApps".loc)
                                        .font(.system(.title2).bold())
                                    Spacer()
                                }
                                
                                ForEach(filteredHiddenApps, id: \.self) { app in
                                    LCAppBanner(appModel: app, delegate: self)
                                }
                                .transition(.scale)
                                
                            }
                            .padding()
                            .transition(.opacity)
                            .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredHiddenApps)
                            
                            if sharedModel.hiddenApps.count == 0 {
                                Text("lc.appList.hideAppTip".loc)
                                    .foregroundStyle(.gray)
                            }
                        }
                    } else if sharedModel.hiddenApps.count > 0 {
                        LazyVStack {
                            HStack {
                                Text("lc.appList.hiddenApps".loc)
                                    .font(.system(.title2).bold())
                                Spacer()
                            }
                            ForEach(filteredHiddenApps, id: \.self) { app in
                                if sharedModel.isHiddenAppUnlocked {
                                    LCAppBanner(appModel: app, delegate: self)
                                } else {
                                    LCAppSkeletonBanner()
                                }
                            }
                            .animation(.easeInOut, value: sharedModel.isHiddenAppUnlocked)
                            .onTapGesture {
                                Task { await authenticateUser() }
                            }
                        }
                        .padding()
                        .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredHiddenApps)
                    }

                    let appCount = sharedModel.isHiddenAppUnlocked ? filteredApps.count + filteredHiddenApps.count : filteredApps.count
                    // W5/A1: the headline counts ORIGINALS; copies
                    // are the «+N نسخة» line beneath it.
                    let originalsCount = appCount - presentationCloneCount
                    Text(appCount > 0 || searchContext.debouncedQuery != "" ? "lc.appList.appCounter %lld".localizeWithFormat(originalsCount) : (sharedModel.multiLCStatus == 2 ? "lc.appList.convertToSharedToShowInLC2".loc : "lc.appList.installTip".loc))
                        .padding(.horizontal)
                        .foregroundStyle(.gray)
                        .animation(searchContext.isTyping ? nil : .easeInOut, value: appCount)
                        .onTapGesture(count: 3) {
                            Task { await authenticateUser() }
                        }
                    if presentationCloneCount > 0, appCount > 0 || searchContext.debouncedQuery != "" {
                        Text("+\(presentationCloneCount) نسخة")
                            .padding(.horizontal)
                            .foregroundStyle(.gray)
                    }
                }.animation(searchContext.isTyping ? nil : .easeInOut, value: LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding"))

                if sharedModel.multiLCStatus == 2 {
                    Text("lc.appList.manageInPrimaryTip".loc).foregroundStyle(.gray).padding()
                }

            }
            .navigationBarProgressBar(show:$installprogressVisible, progress: $installProgressPercentage)
            .coordinateSpace(name: "scroll")
            .onAppear {
                if !didAppear {
                    onAppear()
                }
            }
            
            .navigationTitle("lc.appList.myApps".loc)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if sharedModel.multiLCStatus != 2 {
                        if !installprogressVisible {
                            Menu {
                                
                                Button("lc.appList.installFromIpa".loc, systemImage: "doc.badge.plus", action: {
                                    choosingIPA = true
                                })
                                Button("lc.appList.installFromUrl".loc, systemImage: "link.badge.plus", action: {
                                    Task{ await startInstallFromUrl() }
                                })
                            } label: {
                                Label("add", systemImage: "plus")
                            }
                            
                        } else {
                            ProgressView().progressViewStyle(.circular).padding(.horizontal, 8)
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if(UserDefaults.sideStoreExist()) {
                        Button {
                            LCUtils.openSideStore(delegate: self)
                        } label: {
                            IconImageView(icon: BuiltInSideStoreAppInfo.shared.iconIsDarkIcon(darkModeIcon))
                                .frame(width: UIFont.preferredFont(forTextStyle: .body).lineHeight, height: UIFont.preferredFont(forTextStyle: .body).lineHeight)

                        }
                    } else {
                        Button("Help", systemImage: "questionmark") {
                            helpPresent = true
                        }
                    }
                    

                }
                
                ToolbarItem(placement: .topBarTrailing) {
                    Button("lc.appList.openLink".loc, systemImage: "link", action: {
                        Task { await onOpenWebViewTapped() }
                    })
                }
                
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort by", selection: $sharedAppSortManager.appSortType) {
                            ForEach(AppSortType.allCases, id: \.self) { sortType in
                                Label(sortType.displayName, systemImage: sortType.systemImage)
                                    .tag(sortType)
                            }
                        }
                        .onChange(of: sharedAppSortManager.appSortType) { newValue in
                            if sharedAppSortManager.appSortType == .custom {
                                customSortViewPresent = true
                            }
                        }
                        if sharedAppSortManager.appSortType == .custom {
                            Divider()
                            
                            Button {
                                customSortViewPresent = true
                            } label: {
                                Label("lc.appList.sort.customManage".loc, systemImage: "slider.horizontal.3")
                            }
                        }
                        // RafiSign batch 1 (F7): the visual-hide overflow.
                        Divider()
                        Button {
                            showHiddenApps = true
                        } label: {
                            Label("التطبيقات المخفية", systemImage: "eye.slash")
                        }
                    } label: {
                        Label("Sort by", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: $errorShow){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        .betterFileImporter(isPresented: $choosingIPA, types: [.ipa, .tipa], multiple: false, callback: { fileUrls in
            Task { await startInstallApp(fileUrls[0]) }
        }, onDismiss: {
            choosingIPA = false
        })
        .alert("lc.webView.runApp".loc, isPresented: $runWhenMultitaskAlert.show) {
            Button(role: .destructive) {
                runWhenMultitaskAlert.close(result: true)
            } label: {
                Text("lc.common.continue".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                runWhenMultitaskAlert.close(result: false)
            }
        } message: {
            Text("lc.appBanner.confirmRunWhenMultitasking".loc)
        }
        .alert("lc.appList.generatedIconStyleSelector.title".loc, isPresented:$generatedIconStyleSelector.show) {
            Button {
                generatedIconStyleSelector.close(result: .Light)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.light".loc)
            }
            Button {
                generatedIconStyleSelector.close(result: .Dark)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.dark".loc)
            }
            Button {
                generatedIconStyleSelector.close(result: .Original)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.original".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                generatedIconStyleSelector.close(result: nil)
            }
        }
        .textFieldAlert(
            isPresented: $webViewUrlInput.show,
            title:  "lc.appList.enterUrlTip".loc,
            text: $webViewUrlInput.initVal,
            placeholder: "scheme://",
            action: { newText in
                webViewUrlInput.close(result: newText)
            },
            actionCancel: {_ in
                webViewUrlInput.close(result: nil)
            }
        )
        .textFieldAlert(
            isPresented: $installUrlInput.show,
            title:  "lc.appList.installUrlInputTip".loc,
            text: $installUrlInput.initVal,
            placeholder: "https://",
            action: { newText in
                installUrlInput.close(result: newText)
            },
            actionCancel: {_ in
                installUrlInput.close(result: nil)
            }
        )
        .sheet(isPresented: $jitAlert.show, onDismiss: {
            jitAlert.close(result: false)
        }) {
            JITEnablingModal
        }
        .onChange(of: jitAlert.show) { newValue in
            sharedModel.isJITModalOpen = newValue
        }
        .fullScreenCover(isPresented: $webViewOpened) {
            LCWebView(url: $webViewURL, isPresent: $webViewOpened, itmsServicesHandler: { urlStr in
                await installFromPlist(urlStr: urlStr)
            })
        }
        .fullScreenCover(isPresented: $safariViewOpened) {
            SafariView(url: $safariViewURL)
        }
        .sheet(isPresented: $helpPresent) {
            LCHelpView(isPresent: $helpPresent)
        }
        .sheet(isPresented: $customSortViewPresent) {
            LCCustomSortView()
        }
        // RafiSign 2.5.0 (Wave C): THE canonical install sheet.
        // Every install entry (share, catalog, picker, URL, update)
        // builds one RafiSignInstallRequest and lands here.
        .sheet(item: $installPresenter.session, onDismiss: { installPresenter.sheetDismissed() }) { session in
            RafiSignInstallSheetView(session: session)
        }
        // RafiSign batch 1 (F7): visually hidden guests.
        .sheet(isPresented: $showHiddenApps) {
            NavigationView {
                RafiSignHiddenAppsView()
            }
        }
        .onAppear() {
            if !isViewAppeared {
                if let webpageUrlStr = UserDefaults.standard.string(forKey: "webPageToOpen") {
                    Task { await openWebView(urlString: webpageUrlStr) }
                    UserDefaults.standard.set(nil, forKey: "webPageToOpen")
                }
                
                guard sharedModel.selectedTab == .apps, let link = sharedModel.deepLink else { return }
                sharedModel.deepLink = nil
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == .apps, let link else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
        .onDrop(of: [.url], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                guard let url else { return }
                Task {
                    guard let urlToOpen = await webViewUrlInput.open(initVal: url.absoluteString), urlToOpen != "" else {
                        return
                    }
                    await openWebView(urlString: urlToOpen)
                }
            }
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.InstallAppNotification)) { obj in
            if let obj2 = obj.object as? [String: Any], let installUrl = obj2["url"] as? URL {
                Task { await installFromUrl(urlStr: installUrl.absoluteString) }
            }
        }
        .searchable(text: $searchContext.query)
        // RafiSign batch 2 (pass 2c): the first-entry apps tour — a
        // bottom card over the list, offered once per install (flag
        // RafiSignAppsTourDone.v1) and replayable from the repair
        // screen. A deep-link launch always wins over it: the offer
        // is checked on plain entries only, and handleURL drops the
        // card if a link arrives while it is up.
        .overlay {
            if showAppsTour {
                RafiSignAppsTourView {
                    showAppsTour = false
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showAppsTour)
        // RafiSign 2.5.1 (W7): the explainer pager — full-screen
        // over the list, offered once on the first plain entry,
        // ahead of the tour. Its finish chains into the tour offer;
        // its setup door opens the existing checklist through the
        // same navigation seam the install sheet's repair door
        // uses.
        .overlay {
            if showExplainer {
                RafiSignExplainerView(
                    onFinish: {
                        showExplainer = false
                        maybeShowAppsTour()
                    },
                    onStartSetup: {
                        showExplainer = false
                        openNavigationView(view: AnyView(RafiSignOnboardingView()))
                    })
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showExplainer)
        // RafiSign 2.5.1 (W7): the JIT card host for this tab (J4 —
        // the cert-expiring card is offered from the status
        // header). Never stacked over the explainer or the tour.
        .overlay {
            if !showExplainer, !showAppsTour {
                RafiSignJITCardOverlay()
            }
        }
        .onAppear {
            maybeShowExplainer()
            maybeShowAppsTour()
        }
        .onReceive(NotificationCenter.default.publisher(for: RafiSignAppsTour.replayNotification)) { _ in
            maybeShowAppsTour()
        }
        .onReceive(NotificationCenter.default.publisher(for: RafiSignExplainer.replayNotification)) { _ in
            maybeShowExplainer()
        }

    }
    
    var JITEnablingModal : some View {
        NavigationView {
            ScrollViewReader { proxy in
                ScrollView {
                    Text("lc.appBanner.waitForJitMsg".loc)
                        .padding(.vertical)
                        .id(0)
                    
                    HStack {
                        Text(jitLog)
                            .font(.system(size: 12).monospaced())
                            .fixedSize(horizontal: false, vertical: false)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .onAppear {
                    proxy.scrollTo(0)
                }
            }
            .navigationTitle("lc.appBanner.waitForJitTitle".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("lc.common.cancel".loc, role: .cancel) {
                        jitAlert.close(result: false)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        jitAlert.close(result: true)
                    } label: {
                        Text("lc.appBanner.jitLaunchNow".loc)
                    }
                }
            }
        }
    }
    
    func onOpenWebViewTapped() async {
        guard let urlToOpen = await webViewUrlInput.open(), urlToOpen != "" else {
            return
        }
        await openWebView(urlString: urlToOpen)
        
    }
    func onAppear() {
        for app in sharedModel.apps {
            app.delegate = self
        }
        for app in sharedModel.hiddenApps {
            app.delegate = self
        }
        didAppear = true
    }
    
    
    func openWebView(urlString: String) async {
        guard var urlToOpen = URLComponents(string: urlString), urlToOpen.url != nil else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }
        if urlToOpen.scheme == nil || urlToOpen.scheme! == "" {
            urlToOpen.scheme = "https"
        }
        
        if urlToOpen.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: urlString)
            return
        }
        
        if urlToOpen.scheme != "https" && urlToOpen.scheme != "http" {
            var appToLaunch : LCAppModel? = nil
            var appListsToConsider = [sharedModel.apps]
            if sharedModel.isHiddenAppUnlocked || !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                appListsToConsider.append(sharedModel.hiddenApps)
            }
            appLoop:
            for appList in appListsToConsider {
                for app in appList {
                    if let schemes = app.appInfo.urlSchemes() {
                        for scheme in schemes {
                            if let scheme = scheme as? String, scheme == urlToOpen.scheme {
                                appToLaunch = app
                                break appLoop
                            }
                        }
                    }
                }
            }


            guard let appToLaunch = appToLaunch else {
                errorInfo = "lc.appList.schemeCannotOpenError %@".localizeWithFormat(urlToOpen.scheme!)
                errorShow = true
                return
            }
            
            if appToLaunch.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return
                    }
                } catch {
                    errorInfo = error.localizedDescription
                    errorShow = true
                    return
                }
            }
            
            do {
                try await appToLaunch.runApp(urlStr: urlToOpen.url!.absoluteString)
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            
            return
        }
        webViewURL = urlToOpen.url!
        if webViewOpened {
            webViewOpened = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: {
                webViewOpened = true
            })
        } else {
            webViewOpened = true
        }
    }


    
    // RafiSign 2.5.0 (Wave C): every install entry builds one
    // RafiSignInstallRequest and presents the canonical sheet.
    // The old installIpaFile seam (stage -> folder-name replace
    // alert -> F3 card -> sign -> register, listed even when the
    // signing failed) is retired; the sheet's session owns the
    // whole flow now (RafiSignInstallSheet.swift).
    func presentInstall(_ request: RafiSignInstallRequest) {
        installPresenter.present(request, sharedModel: sharedModel, appDelegate: self,
            onOpenApp: { relativePath in
                Task { await self.launchAppWithBundleId(bundleId: relativePath, container: nil) }
            },
            onOpenRepair: {
                self.openNavigationView(view: AnyView(RafiSignRepairView()))
            })
    }

    func startInstallApp(_ fileUrl:URL) async {
        // The file picker's temp copy is deleted by the presenter
        // once the sheet is done with it (cleanupURLs) — the same
        // lifetime the old startInstallApp gave it.
        presentInstall(RafiSignInstallRequest(
            payload: .file(fileUrl),
            context: .init(kind: .manualFile, sourceURL: nil, catalogEntryID: nil,
                           accountBanFlag: false, origin: .manualFile),
            cleanupURLs: [fileUrl]))
    }

    func startInstallFromUrl() async {
        guard let installUrlStr = await installUrlInput.open(), installUrlStr.count > 0 else {
            return
        }
        if let url = URL(string:installUrlStr), url.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: installUrlStr)
            return
        }
        // Wave C: a typed URL is a link the user entered — the
        // context says so (kind manualSource keeps its source URL
        // for update checks; the source line reads «رابط نزلته انت»).
        // W3: this call passes its own context's token, so it can
        // never accidentally bind a deep-link-bound context that
        // happens to be in flight (nor lose its own to one).
        let context = RafiSignPendingInstall.Context(kind: .manualSource, sourceURL: installUrlStr,
                                                     catalogEntryID: nil, accountBanFlag: false,
                                                     origin: .sharedLink)
        RafiSignPendingInstall.set(context)
        await installFromUrl(urlStr: installUrlStr, contextToken: context.token)
    }

    func installFromPlist(urlStr: String) async {
        // Wave C: one install at a time — the sheet is the install.
        if installPresenter.session != nil {
            return
        }
        
        if sharedModel.multiLCStatus == 2 {
            errorInfo = "lc.appList.manageInPrimaryTip".loc
            errorShow = true
            return
        }
        
        var plistUrlStr = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if plistUrlStr.lowercased().hasPrefix("itms-services://") {
            if let urlComponents = URLComponents(string: plistUrlStr),
               let queryItems = urlComponents.queryItems,
               let urlParam = queryItems.first(where: { $0.name == "url" })?.value {
                plistUrlStr = urlParam
            } else {
                errorInfo = "lc.appList.plistInvalidError".loc
                errorShow = true
                return
            }
        }
        
        guard let plistUrl = URL(string: plistUrlStr) else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }
        
        do {
            let (data, _) = try await URLSession.shared.data(from: plistUrl)
            
            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let items = plist["items"] as? [[String: Any]],
                  let firstItem = items.first,
                  let assets = firstItem["assets"] as? [[String: Any]] else {
                errorInfo = "lc.appList.plistParseError".loc
                errorShow = true
                return
            }
            
            var ipaUrlStr: String?
            for asset in assets {
                if let kind = asset["kind"] as? String, kind == "software-package",
                   let url = asset["url"] as? String {
                    ipaUrlStr = url
                    break
                }
            }
            
            guard let ipaUrlStr else {
                errorInfo = "lc.appList.plistNoIpaError".loc
                errorShow = true
                return
            }
            
            await installFromUrl(urlStr: ipaUrlStr)
            
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
    
    /// Wave C convergence point: every URL-shaped install entry
    /// (deep link, share handoff, notification, plist resolution,
    /// typed URL) lands here and becomes ONE RafiSignInstallRequest
    /// for the canonical sheet. A pending context set by the entry
    /// (catalog tap, update offer, typed URL) is consumed here —
    /// the single consume point; without one, the origin is how the
    /// link arrived (shared file / shared link).
    ///
    /// W3: deep-link producers embed their pending context's token
    /// in the link (`ctx`); when a token arrives, ONLY that token's
    /// context is consumed — an intervening token-less install can
    /// neither steal it nor be bound to it, and this request can
    /// never consume a context minted for a different link.
    func installFromUrl(urlStr: String, contextToken: String? = nil) async {
        // ignore any install request if the sheet is already up
        if installPresenter.session != nil {
            return
        }

        if sharedModel.multiLCStatus == 2 {
            errorInfo = "lc.appList.manageInPrimaryTip".loc
            errorShow = true
            return
        }

        guard let installUrl = URL(string: urlStr) else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }

        let pending: RafiSignPendingInstall.Context?
        if let contextToken {
            pending = RafiSignPendingInstall.consume(matching: contextToken)
        } else {
            pending = RafiSignPendingInstall.consume()
        }
        if installUrl.isFileURL {
            let fileExtension = installUrl.pathExtension.lowercased()
            if fileExtension != "ipa" && fileExtension != "tipa" {
                errorInfo = "lc.appList.urlFileIsNotIpaError".loc
                errorShow = true
                return
            }
            var context = pending ?? RafiSignPendingInstall.Context(kind: .manualFile, sourceURL: nil, catalogEntryID: nil, accountBanFlag: false)
            if pending == nil { context.origin = .sharedFile }
            presentInstall(RafiSignInstallRequest(payload: .file(installUrl), context: context,
                                                  cleanupURLs: sharedInstallInboxCleanup(for: installUrl)))
        } else {
            var context = pending ?? RafiSignPendingInstall.Context(kind: .manualFile, sourceURL: nil, catalogEntryID: nil, accountBanFlag: false)
            if pending == nil { context.origin = .sharedLink }
            presentInstall(RafiSignInstallRequest(payload: .remoteURL(installUrl), context: context))
        }
    }

    /// Giant audit F-2: a data-representation share lands as a copy
    /// WE staged in the app-group SharedInstallInbox (ShareModels'
    /// writeSharedDataToGroupContainer) — not the user's own file —
    /// so it joins cleanupURLs and the presenter deletes it once
    /// the sheet is done with it, the picker's temp-copy lifetime
    /// (the session stages its own copy before any use, so the
    /// original is free to go at dismissal). Any other file URL —
    /// the user's own files, deep-link payloads — is never
    /// registered. The inbox writer names flat files only, so a
    /// direct-parent match is the exact test.
    private func sharedInstallInboxCleanup(for fileURL: URL) -> [URL] {
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: LCSharedUtils.appGroupID()) else { return [] }
        let inbox = group.appendingPathComponent("SharedInstallInbox", isDirectory: true).standardizedFileURL
        guard fileURL.standardizedFileURL.deletingLastPathComponent() == inbox else { return [] }
        return [fileURL]
    }

    func removeApp(app: LCAppModel) {
        // RafiSign batch 1 (F5): snapshot before uninstall, always.
        RafiSignSnapshots.createSnapshot(of: app)
        if let bundleID = app.appInfo.bundleIdentifier() {
            RafiSignGuestSources.removeRecord(for: bundleID)
        }
        DispatchQueue.main.async {
            sharedModel.apps.removeAll { now in
                return app == now
            }
            sharedModel.hiddenApps.removeAll { now in
                return app == now
            }
            
        }
    }
    
    func changeAppVisibility(app: LCAppModel) {
        DispatchQueue.main.async {
            if app.appInfo.isHidden {
                sharedModel.apps.removeAll { now in
                    return app == now
                }
                if !sharedModel.hiddenApps.contains(app) {
                    sharedModel.hiddenApps.append(app)
                }
                UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                    .removeObjects(in: app.appInfo.urlSchemes() as! [Any])
            } else {
                sharedModel.hiddenApps.removeAll { now in
                    return app == now
                }
                if !sharedModel.apps.contains(app) {
                    sharedModel.apps.append(app)
                }
                UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                    .addObjects(from: app.appInfo.urlSchemes() as! [Any])
            }
            
        }
    }
    
    func launchAppWithBundleId(bundleId : String, container : String?, urlStr: String? = nil, forceJIT: Bool? = nil, fullscreen: Bool? = nil) async {
        if bundleId == "" {
            return
        }
        var appFound : LCAppModel? = nil
        var isFoundAppLocked = false
        for app in sharedModel.apps {
            if app.appInfo.relativeBundlePath == bundleId {
                appFound = app
                if app.appInfo.isLocked {
                    isFoundAppLocked = true
                }
                break
            }
        }
        if appFound == nil && !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
            for app in sharedModel.hiddenApps {
                if app.appInfo.relativeBundlePath == bundleId {
                    appFound = app
                    isFoundAppLocked = true
                    break
                }
            }
        }
        
        if appFound == nil && bundleId == "builtinSideStore" {
            appFound = LCAppModel(appInfo: BuiltInSideStoreAppInfo.shared)
        }
        
        if isFoundAppLocked && !sharedModel.isHiddenAppUnlocked {
            do {
                let result = try await LCUtils.authenticateUser()
                if !result {
                    return
                }
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
                return
            }
        }
        
        guard let appFound else {
            errorInfo = "lc.appList.appNotFoundError".loc
            errorShow = true
            return
        }

        do {
            try await appFound.runApp(multitask: nil, containerFolderName: container, urlStr: urlStr, forceJIT: forceJIT, fullscreen: fullscreen)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
        
    }
    
    func authenticateUser() async {
        do {
            if !(try await LCUtils.authenticateUser()) {
                return
            }
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
            return
        }
    }
    
    func jitLaunch(appName: String, classicMode: UInt) async {
        await jitLaunch(withScript: "", appName: appName, classicMode: classicMode)
    }

    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async {
        await MainActor.run {
            jitLog = ""
        }
        let enableJITTask = Task {
            
            let _ = await LCUtils.askForJIT(withScript: script, appName: appName, classicMode: classicMode) { newMsg in
                Task { await MainActor.run {
                    self.jitLog += "\(newMsg)\n"
                }}
            }
            guard let _ = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) else {
                return
            }
        }
        guard let result = await jitAlert.open(), result else {
            UserDefaults.standard.removeObject(forKey: "selected")
            enableJITTask.cancel()
            return
        }
        LCSharedUtils.launchToGuestApp(withClassicMode: classicMode)

    }
    
    func jitLaunch(withPID pid: Int, withScript script: String? = nil, appName: String) async {
        await MainActor.run {
            let encodedData = script?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
                
            
            if let jitEnabler = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) {
                if jitEnabler == .StosDebug || jitEnabler == .StosDebugLC {
                    let encoded = encodedData.map { "&script=\($0)" } ?? ""
                    if jitEnabler == .StosDebugLC {
                        if let app = sharedModel.apps.first(where: { app in
                            return app.appInfo.urlSchemes().contains("stosdebug") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            if var url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&relaunchApp=false& forcePID=true\(encoded)") {
                                Task { await openWebView(urlString: url.absoluteString) }
                            }
                        } else {
                            errorInfo = "StosDebug is not found. Please install it first and switch it to shared app."
                            errorShow = true
                            return
                        }
                    } else {
                        if var url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&forcePID=true\(encoded)") {
                            UIApplication.shared.open(url)
                        }
                    }
                    return
                }
                
                let encoded = encodedData.map { "&script-data=\($0)" } ?? ""
                if let url = URL(string: "stikjit://enable-jit?bundle-id=\(Bundle.main.bundleIdentifier!)&pid=\(pid)\(encoded)") {
                    if jitEnabler == .StikJITLC {
                        if let app = sharedModel.apps.first(where: { app in
                            return app.appInfo.urlSchemes().contains("stikjit") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            Task { await openWebView(urlString: url.absoluteString) }
                        } else {
                            errorInfo = "StikDebug is not found. Please install it first and switch it to shared app."
                            errorShow = true
                            return
                        }
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
            }
        }
    }

    func showRunWhenMultitaskAlert() async -> Bool? {
        return await runWhenMultitaskAlert.open()
    }
    
    func installMdm(data: Data) {
        safariViewURL = URL(string:"data:application/x-apple-aspen-config;base64,\(data.base64EncodedString())")!
        safariViewOpened = true
    }
    
    func openNavigationView(view: AnyView) {
        navigateTo = view
        isNavigationActive = true
    }
    
    func promptForGeneratedIconStyle() async -> GeneratedIconStyle? {
        if #available(iOS 18.0, *) {
            return await generatedIconStyleSelector.open()
        } else {
            return .Light
        }
        
    }
    
    func closeNavigationView() {
        isNavigationActive = false
        navigateTo = nil
    }
    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    /// RafiSign batch 2 (pass 2c): offer the first-entry tour when
    /// this is a plain entry — never while a deep link is pending
    /// or a launch was just handled (the launch owns the screen
    /// then; the tour waits for the next plain entry, because its
    /// done flag is only set when the tour is finished or skipped).
    func maybeShowAppsTour() {
        guard !showAppsTour, !RafiSignAppsTour.isDone else { return }
        // RafiSign 2.5.1 (W7): the explainer precedes the tour —
        // while it is up (or still owed), the tour waits; the
        // explainer's finish offers the tour again.
        guard !showExplainer, RafiSignExplainer.isDone else { return }
        guard sharedModel.deepLink == nil else { return }
        guard !RafiSignAppsTour.deepLinkHandledRecently else { return }
        showAppsTour = true
    }

    /// RafiSign 2.5.1 (W7): offer the first-run explainer on a
    /// plain entry only — the same deep-link discipline as the
    /// tour (a launch owns the screen; the explainer waits for
    /// the next plain entry, because its done flag is only set
    /// when it is finished or skipped).
    func maybeShowExplainer() {
        guard !showExplainer, !RafiSignExplainer.isDone else { return }
        guard sharedModel.deepLink == nil else { return }
        guard !RafiSignAppsTour.deepLinkHandledRecently else { return }
        showExplainer = true
    }

    func handleURL(url : URL) {
        // RafiSign batch 2 (pass 2c): a deep-link launch always wins
        // over the apps tour — stamp it (so an onAppear racing this
        // handler defers) and drop the card if it happens to be up.
        RafiSignAppsTour.noteDeepLinkHandled()
        showAppsTour = false
        // RafiSign 2.5.1 (W7): the launch wins over the explainer
        // too — drop the pager unstamped, like the tour.
        showExplainer = false
        if url.isFileURL {
            Task { await installFromUrl(urlStr: url.absoluteString) }
            return
        }
        
        if (url.scheme == "sidestore" || url.scheme == "rafisign") && UserDefaults.sideStoreExist() {
            UserDefaults.standard.setValue(url.absoluteString, forKey: "launchAppUrlScheme")
            LCUtils.openSideStore(delegate: self)
            return
        }
        
        if url.host == "open-web-page" || url.host == "open-url" {
            if let urlComponent = URLComponents(url: url, resolvingAgainstBaseURL: false), let queryItem = urlComponent.queryItems?.first {
                if queryItem.value?.isEmpty ?? true {
                    return
                }
                
                if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                   let decodedUrl = String(data: decodedData, encoding: .utf8) {
                    Task { await openWebView(urlString: decodedUrl) }
                }
            }
        } else if url.host == "livecontainer-launch" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var bundleId : String? = nil
                var containerName : String? = nil
                var forceJIT: Bool? = nil
                var fullscreen: Bool? = nil
                var urlStr: String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "bundle-name", let bundleId1 = queryItem.value {
                        bundleId = bundleId1
                    } else if queryItem.name == "rafisign-fullscreen", queryItem.value == "1" {
                        // RafiSign batch 2 (B2-12): shortcut launch —
                        // open the guest already fullscreen.
                        fullscreen = true
                    } else if queryItem.name == "container-folder-name", let containerName1 = queryItem.value {
                        containerName = containerName1
                    } else if queryItem.name == "jit", let forceJIT1 = queryItem.value {
                        if forceJIT1 == "true" {
                            forceJIT = true
                        } else if forceJIT1 == "false" {
                            forceJIT = false
                        }
                    } else if queryItem.name == "open-url" {
                        if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                           let decodedUrl = String(data: decodedData, encoding: .utf8) {
                            urlStr = decodedUrl
                        }
                    }
                }
                if let bundleId, bundleId != "ui"{
                    Task { await launchAppWithBundleId(bundleId: bundleId, container: containerName, urlStr: urlStr, forceJIT: forceJIT, fullscreen: fullscreen) }
                }
            }
        } else if url.host == "install" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var installUrl : String? = nil
                var contextToken : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        installUrl = installUrl1
                    } else if queryItem.name == "ctx", let token = queryItem.value {
                        // W3: the pending context's per-request token,
                        // embedded by the catalog tap / update offer.
                        contextToken = token
                    }
                }
                if let installUrl {
                    Task { await installFromUrl(urlStr: installUrl, contextToken: contextToken) }
                }
            }
        }
    }
    
}

extension View {
    func apply<V: View>(@ViewBuilder _ block: (Self) -> V) -> V { block(self) }
}
