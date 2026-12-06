import SwiftUI

/// الإعدادات — the one-time token entry. The token is stored in Keychain
/// and sent as the X-Token header on every request.
struct SettingsView: View {
    @EnvironmentObject var store: PanelStore

    @State private var tokenField = ""
    @State private var savedNote = false

    private enum UpdateState {
        case idle
        case checking
        case upToDate
        case available(UpdateChecker.Manifest)
        case downloading
        case error(String)
    }

    @State private var updateState: UpdateState = .idle
    @State private var shareItem: ShareItem?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    PanelCard(title: "رمز الاتصال", systemImage: "key.fill") {
                        Text("هذا الرمز ينحط مرة وحدة بس. ينحفظ بمخزن مفاتيح الجهاز وما ينشاف بعد الحفظ.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.softInk)

                        SecureField("الصق الرمز هنا", text: $tokenField, prompt: Text("الصق الرمز هنا").foregroundColor(Theme.softInk))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .padding(12)
                            .background(Theme.ivory)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            guard !tokenField.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            KeychainStore.saveToken(tokenField)
                            tokenField = ""
                            savedNote = true
                            Task { await store.refresh() }
                        } label: {
                            Text("حفظ الرمز")
                                .font(.headline)
                                .foregroundStyle(Theme.ivory)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        // Not .disabled: SwiftUI dims a disabled
                        // borderedProminent button until its white
                        // label is unreadable on the pale fill
                        // (device screenshots, 2026-12-05). Instead
                        // the empty state gets a full-contrast ink
                        // tint and hit-testing is blocked.
                        .tint(tokenField.trimmingCharacters(in: .whitespaces).isEmpty ? Theme.softInk : Theme.palm)
                        .allowsHitTesting(!tokenField.trimmingCharacters(in: .whitespaces).isEmpty)

                        if store.hasToken {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.palm)
                                Text("أكو رمز محفوظ على هذا الجهاز")
                                    .font(.caption)
                                    .foregroundStyle(Theme.softInk)
                            }
                        }
                        if savedNote {
                            Text("انحفظ. إذا الرمز صح، الرئيسية راح تعرض حالة الكالي هسه.")
                                .font(.caption)
                                .foregroundStyle(Theme.palm)
                        }

                        Button(role: .destructive) {
                            KeychainStore.deleteToken()
                            savedNote = false
                            Task { await store.refresh() }
                        } label: {
                            Text("مسح الرمز المحفوظ")
                                .font(.subheadline)
                        }
                        .padding(.top, 4)
                    }

                    PanelCard(title: "الاتصال", systemImage: "network") {
                        Text("التطبيق يجرّب عنوان Tailscale أولاً، وبعده عنوان شبكة البيت:")
                            .font(.subheadline)
                            .foregroundStyle(Theme.softInk)
                        ForEach(PanelAPI.baseURLs, id: \.self) { base in
                            Text(base)
                                .font(.caption.monospaced())
                                .foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // وضع التحكم بالآيفون — embedded WebDriverAgent
                    // server (proof of concept, 1.3.0). See AgentMode.swift
                    // and INTEGRATION-REPORT.md.
                    AgentModeSection()

                    if let days = CertInfo.daysRemaining {
                        PanelCard(title: "شهادة اللوحة", systemImage: "checkmark.seal.fill") {
                            if days < 0 {
                                Text("الشهادة انتهت — جدّد اللوحة من المحرك")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.clay)
                            } else {
                                Text("شهادة اللوحة: باقي \(days) يوم")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(days <= 2 ? Color.orange : Theme.ink)
                                Text("هاي شهادة توقيع اللوحة نفسها. من تخلص، اللوحة ما تنفتح إلا تجدّدها من المحرك.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.softInk)
                            }
                        }
                    }

                    PanelCard(title: "تحديث التطبيق", systemImage: "arrow.down.circle.fill") {
                        Text("النسخة الحالية: \(UpdateChecker.currentVersion)")
                            .font(.subheadline)
                            .foregroundStyle(Theme.softInk)

                        switch updateState {
                        case .idle:
                            EmptyView()
                        case .checking:
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("جاري الفحص...")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.softInk)
                            }
                        case .upToDate:
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.palm)
                                Text("أنت على أحدث نسخة")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.palm)
                            }
                        case .available(let manifest):
                            VStack(alignment: .leading, spacing: 8) {
                                Text("أكو نسخة جديدة: \(manifest.version)")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.ink)
                                if let notes = manifest.notes, !notes.isEmpty {
                                    Text(notes)
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.softInk)
                                }
                                Text("التنزيل يفتح لك ملف التثبيت — أرسله إلى RafiSign وثبّته فوق النسخة الحالية. رمز الاتصال وبياناتك ما تنمسح.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.softInk)
                                Button {
                                    Task { await downloadUpdate(manifest) }
                                } label: {
                                    Text("تنزيل وتثبيت")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.clay)
                            }
                        case .downloading:
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("جاري التنزيل...")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.softInk)
                            }
                        case .error(let message):
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(Theme.clay)
                        }

                        Button {
                            Task { await checkForUpdate() }
                        } label: {
                            Text("تحديث التطبيق")
                                .font(.headline)
                                .foregroundStyle(Theme.ivory)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.palm)
                        // Same readability rule as the save button:
                        // block taps while busy without the washed-
                        // out .disabled dimming.
                        .allowsHitTesting(!isUpdateBusy)
                    }

                    Text("رافي — من تطوير RAFI\ndev-rafi.me")
                        .font(.caption)
                        .foregroundStyle(Theme.softInk)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .padding(16)
            }
            .background(Theme.ivory)
            .navigationTitle("الإعدادات")
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
        }
    }

    private var isUpdateBusy: Bool {
        switch updateState {
        case .checking, .downloading: return true
        default: return false
        }
    }

    private func checkForUpdate() async {
        updateState = .checking
        do {
            let manifest = try await UpdateChecker.fetchManifest()
            if UpdateChecker.isNewer(manifest.version, than: UpdateChecker.currentVersion) {
                updateState = .available(manifest)
            } else {
                updateState = .upToDate
            }
        } catch {
            updateState = .error("ما كدرت أوصل لمعلومات التحديث. تأكد من النت وحاول مرة ثانية.")
        }
    }

    private func downloadUpdate(_ manifest: UpdateChecker.Manifest) async {
        updateState = .downloading
        do {
            let file = try await UpdateChecker.downloadIPA(from: manifest.ipa_url)
            updateState = .available(manifest)
            shareItem = ShareItem(url: file)
        } catch {
            updateState = .error("فشل تنزيل التحديث. تأكد من النت وحاول مرة ثانية.")
        }
    }
}
