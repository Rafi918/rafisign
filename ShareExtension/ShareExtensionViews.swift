import SwiftUI
import UIKit

struct ShareExtensionRootView: View {
    @ObservedObject var viewModel: ShareExtensionViewModel
    let extensionContext: NSExtensionContext?

    private let columns = [
        GridItem(.adaptive(minimum: 58, maximum: 70), spacing: 10)
    ]

    var body: some View {
        NavigationStack {
            Group {
                // Wave C: an IPA file share gets the one-button
                // trampoline — no picker, no in-extension install
                // tile. The button hands off into RafiSign, where
                // the canonical sheet owns the install.
                if viewModel.shouldShowInstallAction() {
                    trampolineView
                } else {
                    pickerView
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) {
                        viewModel.cancelRequest()
                    }
                }
            }
            .alert("lc.common.error".loc, isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                Button("lc.common.ok".loc) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
            .navigationTitle(Text("رافي ساين"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// The trampoline (design §3.3): generic icon + the file's name
    /// (the extension cannot read inside a 169 MB IPA — identity is
    /// the sheet's stage 1, in the host) + the one button.
    private var trampolineView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "app.badge")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            if let fileURL = viewModel.payload.sharedFileURL {
                Text(fileURL.lastPathComponent)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            Button {
                Task { await viewModel.installSharedFileInLiveContainer(context: extensionContext) }
            } label: {
                Text("ثبّت هذا التطبيق في رافي ساين")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            Button("إلغاء") {
                viewModel.cancelRequest()
            }
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var pickerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let suggested = viewModel.suggestedApps()
                suggestedSection(apps: suggested)

                let regular = viewModel.regularApps()
                let hiddenApps = viewModel.hiddenRegularApps()
                let showHiddenUnlockButton = viewModel.shouldShowHiddenUnlockButton()

                if regular.isEmpty && !showHiddenUnlockButton && !(viewModel.hiddenUnlocked && !hiddenApps.isEmpty) {
                    VStack(spacing: 8) {
                        Image(systemName: "app")
                            .font(.system(size: 28))
                        Text("lc.appList.manageInPrimaryTip".loc)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else {
                    appGridSection(title: "lc.tabView.apps".loc, apps: regular, includesHiddenUnlockButton: showHiddenUnlockButton)
                }

                if viewModel.hiddenUnlocked && !hiddenApps.isEmpty {
                    appGridSection(title: "lc.appList.hiddenApps".loc, apps: hiddenApps)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
    }

    private func suggestedSection(apps: [ShareApp]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("lc.common.suggested".loc)
                .font(.headline)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                if apps.isEmpty {
                    ShareSuggestedPlaceholderLabel()
                } else {
                    ForEach(apps) { app in
                        ShareAppGridEntry(app: app, viewModel: viewModel, extensionContext: extensionContext)
                    }
                }
            }
            // Link routing v1 (§4.5.2): one «دائماً» toggle per
            // recommended guest. Launching with the toggle on stores
            // the guest as this site's remembered default; the next
            // share from the site launches it with no picker at all.
            if viewModel.payload.sharedURL != nil {
                // A3-1: when the domain's association file names no
                // installed guest there are no recommendations — the
                // «دائماً» choice must still exist, or that domain
                // can never gain a remembered default and every share
                // from it asks again. Fall back to every regular
                // guest; the stored default is validated the same
                // way on the fast path either way.
                let recommended = viewModel.recommendedApps()
                let toggleApps = recommended.isEmpty ? viewModel.regularApps() : recommended
                if !toggleApps.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(toggleApps) { app in
                            Toggle(isOn: Binding(
                                get: { viewModel.isAlwaysOpenSelected(app) },
                                set: { viewModel.setAlwaysOpenSelected($0, for: app) }
                            )) {
                                Text("دائماً افتح روابط هذا الموقع بـ\(app.displayName)")
                                    .font(.footnote)
                            }
                        }
                        // Copy honesty (A3-1): links never open by
                        // tapping them inside a chat — iOS gives a
                        // domain's links to its owner's app only.
                        // The share is the road, and this line says
                        // exactly that where the feature explains
                        // itself.
                        Text("الروابط ما تنفتح بالضغط عليها من المحادثة مباشرة — تنفتح بالمشاركة إلى رافي ساين، وتدخل داخل التطبيق اللي تختاره هنا")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func appGridSection(title: String, apps: [ShareApp], includesHiddenUnlockButton: Bool = false) -> some View {
        // Wave C: the view model no longer surfaces the built-in
        // SideStore at all — no launchable tile renders here.
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(apps) { app in
                    ShareAppGridEntry(app: app, viewModel: viewModel, extensionContext: extensionContext)
                }
                if includesHiddenUnlockButton {
                    ShareHiddenUnlockGridEntry(viewModel: viewModel)
                }
            }
        }
    }
}

private struct ShareSuggestedPlaceholderLabel: View {
    var body: some View {
        VStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 52 * 0.2667, style: .continuous)
                .fill(Color(.secondarySystemBackground))
                .overlay {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                }
                .frame(width: 52, height: 52)
            Text(" ")
                .font(.caption)
                .frame(width: 64, height: 32, alignment: .top)
        }
        .frame(width: 64)
        .accessibilityHidden(true)
    }
}

private struct ShareHiddenUnlockGridEntry: View {
    @ObservedObject var viewModel: ShareExtensionViewModel

    var body: some View {
        Button {
            Task { await viewModel.unlockHiddenApps() }
        } label: {
            VStack(spacing: 7) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 52 * 0.2667, style: .continuous))
                Text(" ")
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                    .frame(width: 64, height: 32, alignment: .top)
            }
            .frame(width: 64)
        }
        .buttonStyle(.plain)
    }
}

private struct ShareAppGridEntry: View {
    let app: ShareApp
    @ObservedObject var viewModel: ShareExtensionViewModel
    let extensionContext: NSExtensionContext?

    var body: some View {
        if app.containers.count > 1 {
            NavigationLink {
                ShareContainerSelectionView(app: app, viewModel: viewModel, extensionContext: extensionContext)
            } label: {
                ShareAppGridLabel(app: app)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                Task { await viewModel.launch(app: app, context: extensionContext) }
            } label: {
                ShareAppGridLabel(app: app)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct ShareAppGridLabel: View {
    let app: ShareApp

    var body: some View {
        VStack(spacing: 7) {
            ShareAppIconView(iconURL: app.iconURL)
                .frame(width: 52, height: 52)
            Text(app.displayName)
                .font(.caption)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(.primary)
                .frame(width: 64, height: 32, alignment: .top)
        }
        .frame(width: 64)
    }
}

private struct ShareAppIconView: View {
    let iconURL: URL?

    var body: some View {
        GeometryReader { geometry in
            if let iconURL, let image = UIImage(contentsOfFile: iconURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: geometry.size.width * 0.2667, style: .continuous))
            } else {
                Image(systemName: "app")
                    .font(.system(size: geometry.size.width * 0.56))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.secondary)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: geometry.size.width * 0.2667, style: .continuous))
            }
        }
    }
}

private struct ShareContainerSelectionView: View {
    let app: ShareApp
    @ObservedObject var viewModel: ShareExtensionViewModel
    let extensionContext: NSExtensionContext?

    var body: some View {
        List {
            ForEach(app.containers) { container in
                Button {
                    Task { await viewModel.launch(app: app, container: container, context: extensionContext) }
                } label: {
                    HStack(spacing: 12) {
                        ShareAppIconView(iconURL: app.iconURL)
                            .frame(width: 36, height: 36)
                        Text(container.name)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle(app.displayName)
    }
}
