import SwiftUI
import UIKit

/// Clipboard manager for «رافي» — reads the SAME encrypted store the
/// keyboard extension writes (Shared/ClipStore.swift, App Group
/// container, AES-256-GCM, key in the shared Keychain group).
/// List, pin/unpin, delete, collection filter groundwork, and a
/// panic wipe (destroy the master key = every clip unreadable).
struct ClipboardView: View {
    @State private var clips: [ClipRecord] = []
    @State private var filter: ClipFilter = .all
    @State private var confirmWipe = false
    @State private var confirmClear = false

    enum ClipFilter: String, CaseIterable {
        case all = "الكل"
        case pinned = "المثبتة"
        case links = "روابط"
        case codes = "أكواد وحساس"
        case images = "صور"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.ivory.ignoresSafeArea()
                content
            }
            .navigationTitle("الحافظة")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            Label("حذف كل المقاطع", systemImage: "trash")
                        }
                        Button(role: .destructive) {
                            confirmWipe = true
                        } label: {
                            Label("مسح الطوارئ — تدمير المفتاح", systemImage: "flame")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .confirmationDialog("حذف كل المقاطع؟",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("حذف الكل", role: .destructive) {
                    ClipStore.deleteAll()
                    reload()
                }
                Button("إلغاء", role: .cancel) {}
            }
            .confirmationDialog("مسح الطوارئ يدمّر مفتاح التشفير — كل المقاطع تصير غير قابلة للقراءة نهائياً. متأكد؟",
                                isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("دمّر المفتاح", role: .destructive) {
                    ClipStore.destroyMasterKey()
                    ClipStore.deleteAll()
                    reload()
                }
                Button("إلغاء", role: .cancel) {}
            }
            .task {
                // Capture-at-app-open, same path as the keyboard.
                ClipStore.captureFromPasteboardIfNeeded()
                reload()
            }
            .refreshable {
                ClipStore.captureFromPasteboardIfNeeded()
                reload()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !ClipStore.isAvailable {
            emptyState("التخزين المشترك مو متاح على هذا التثبيت — أعد تثبيت التطبيق حتى تتفعّل الحافظة.")
        } else if clips.isEmpty {
            emptyState("ما عندك مقاطع بعد.\nانسخ أي نص أو صورة وافتح الكيبورد أو التطبيق — تنحفظ هنا مشفّرة.")
        } else {
            VStack(spacing: 0) {
                filterBar
                List {
                    ForEach(filteredClips) { clip in
                        row(for: clip)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            ClipStore.delete(id: filteredClips[index].id)
                        }
                        reload()
                    }
                    .listRowBackground(Theme.card)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ClipFilter.allCases, id: \.self) { item in
                    Button {
                        filter = item
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(filter == item ? Theme.palm : Theme.card)
                            .foregroundStyle(filter == item ? Theme.ivory : Theme.ink)
                            .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func row(for clip: ClipRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName(for: clip))
                .foregroundStyle(clip.isSensitive ? Theme.clay : Theme.palm)
            VStack(alignment: .leading, spacing: 3) {
                Text(clip.preview)
                    .font(.body)
                    .foregroundStyle(clip.isSensitive ? Theme.clay : Theme.ink)
                    .lineLimit(3)
                Text(subtitle(for: clip))
                    .font(.caption)
                    .foregroundStyle(Theme.softInk)
            }
            Spacer()
            Button {
                ClipStore.setPinned(id: clip.id, pinned: !clip.isPinned)
                reload()
            } label: {
                Image(systemName: clip.isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(clip.isPinned ? Theme.palm : Theme.softInk)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .leading) {
            Button(role: .destructive) {
                ClipStore.delete(id: clip.id)
                reload()
            } label: {
                Label("حذف", systemImage: "trash")
            }
        }
        .contextMenu {
            if clip.kind == "text" {
                Button {
                    if let text = ClipStore.text(for: clip) {
                        UIPasteboard.general.string = text
                    }
                } label: {
                    Label("نسخ", systemImage: "doc.on.doc")
                }
                Button {
                    // «نسخ منظّف» — the shared TextCleaner pipeline
                    // (same one the keyboard's smart paste uses):
                    // the cleaned form lands on the pasteboard.
                    if let text = ClipStore.text(for: clip) {
                        UIPasteboard.general.string = TextCleaner.clean(text).text
                    }
                } label: {
                    Label("نسخ منظّف", systemImage: "sparkles")
                }
            }
            Button {
                ClipStore.setPinned(id: clip.id, pinned: !clip.isPinned)
            } label: {
                Label(clip.isPinned ? "إلغاء التثبيت" : "تثبيت",
                      systemImage: clip.isPinned ? "pin.slash" : "pin")
            }
            Button(role: .destructive) {
                ClipStore.delete(id: clip.id)
                reload()
            } label: {
                Label("حذف", systemImage: "trash")
            }
        }
    }

    private func iconName(for clip: ClipRecord) -> String {
        if clip.isSensitive { return "lock.fill" }
        switch clip.kind {
        case "image": return "photo"
        default:
            return clip.preview.contains("http") ? "link" : "text.quote"
        }
    }

    private func subtitle(for clip: ClipRecord) -> String {
        if clip.isSensitive { return "حساس — ينحذف تلقائياً بعد ١٠ دقائق من نسخه" }
        if let collection = clip.collection, !collection.isEmpty {
            return collection
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "ar")
        df.dateFormat = "d MMMM h:mm a"
        df.amSymbol = "ص"
        df.pmSymbol = "م"
        return df.string(from: clip.createdAt)
    }

    private var filteredClips: [ClipRecord] {
        switch filter {
        case .all: return clips
        case .pinned: return clips.filter { $0.isPinned }
        case .links: return clips.filter { $0.kind == "text" && $0.preview.contains("http") }
        case .codes: return clips.filter { $0.isSensitive }
        case .images: return clips.filter { $0.kind == "image" }
        }
    }

    private func emptyState(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "clipboard")
                .font(.system(size: 44))
                .foregroundStyle(Theme.palm)
            Text(text)
                .font(.body)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
    }

    private func reload() {
        clips = ClipStore.allClips()
    }
}
