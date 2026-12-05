import SwiftUI

/// الإعدادات — the one-time token entry. The token is stored in Keychain
/// and sent as the X-Token header on every request.
struct SettingsView: View {
    @EnvironmentObject var store: PanelStore

    @State private var tokenField = ""
    @State private var savedNote = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    PanelCard(title: "رمز الاتصال", systemImage: "key.fill") {
                        Text("هذا الرمز ينحط مرة وحدة بس. ينحفظ بمخزن مفاتيح الجهاز وما ينشاف بعد الحفظ.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.softInk)

                        SecureField("الصق الرمز هنا", text: $tokenField)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .padding(12)
                            .background(Theme.ivory)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            KeychainStore.saveToken(tokenField)
                            tokenField = ""
                            savedNote = true
                            Task { await store.refresh() }
                        } label: {
                            Text("حفظ الرمز")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.palm)
                        .disabled(tokenField.trimmingCharacters(in: .whitespaces).isEmpty)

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

                    Text("لوحة رافي — من تطوير RAFI\ndev-rafi.me")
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
        }
    }
}
