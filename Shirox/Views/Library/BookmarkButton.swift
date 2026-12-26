import SwiftUI

/// Bottom-anchored "save this" button for detail screens. Tapping saves the title to the
/// on-device library (Planning) and opens a sheet to toggle collection membership. The icon
/// fills when the title is already saved. Renders nothing when there is no trackable media.
struct BookmarkButton: View {
    let media: Media?
    var localSource: LocalSource?
    var style: Style = .floating

    enum Style {
        /// The round button floating in a detail screen's corner.
        case floating
        /// A plain toolbar item, as a Mac window's toolbar has.
        case toolbar
        /// A smaller round button in a row of them, as the cinematic detail page has.
        case round
    }

    @ObservedObject private var local = LocalLibraryManager.shared
    @State private var showCollections = false
    /// The button the collections sheet grows out of.
    @Namespace private var collectionsZoom

    private var isSaved: Bool {
        guard let media else { return false }
        return local.isInLibrary(uniqueId: media.uniqueId)
    }

    var body: some View {
        if let media {
            button(for: media)
                .help(isSaved ? String(localized: "library.in_your_library_change_its") : String(localized: "library.save_to_your_library"))
                .zoomSource("collections", in: collectionsZoom, cornerRadius: style == .round ? 23 : 26)
                .adaptiveSheet(isPresented: $showCollections) {
                    LocalCollectionPickerSheet(media: media, localSource: localSource)
                        .zoomingOut(of: "collections", in: collectionsZoom)
                }
        }
    }

    /// Fills with a small pop when the title is saved.
    private var icon: some View {
        ZStack {
            IconView(isSaved ? "bookmark.fill" : "bookmark")
                .id(isSaved)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.55), value: isSaved)
    }

    @ViewBuilder
    private func button(for media: Media) -> some View {
        let action = {
            #if os(iOS)
            if !isSaved { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            #endif
            local.bookmark(media: media, localSource: localSource)   // idempotent: Planning if new
            showCollections = true
        }
        switch style {
        case .floating:
            Button(action: action) {
                icon
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSaved ? Color.accentColor : .primary)
                    .frame(width: 52, height: 52)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    .shadow(color: .black.opacity(0.2), radius: 6, x: 0, y: 3)
            }
            .pressable()
        case .round:
            Button(action: action) {
                icon
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 46, height: 46)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
            }
            .pressable()
        case .toolbar:
            Button(action: action) {
                Label(isSaved ? String(localized: "library.saved") : String(localized: "common.save"), icon: isSaved ? "bookmark.fill" : "bookmark")
            }
        }
    }
}

/// Takes the bookmark button's place while episodes are being picked for download, so the
/// download is a thumb away however far down the list the user has scrolled — the button at
/// the top of the list was the only way to start it. Dimmed until something is picked.
struct FloatingDownloadButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        FloatingBatchButton(icon: "arrow.down", tint: .accentColor, count: count,
                            label: count > 0 ? String(localized: "library.download_episodes \(count)") : String(localized: "library.download"),
                            action: action)
    }
}

/// Select All and Download over the episodes, while they're being picked for download.
struct EpisodeSelectionBar<ID: Hashable>: View {
    /// The episodes shown that aren't downloaded yet.
    let selectable: [ID]
    @Binding var selected: Set<ID>
    let onDownload: () -> Void

    private var allSelected: Bool { !selectable.isEmpty && selectable.allSatisfy(selected.contains) }

    var body: some View {
        HStack {
            Button(allSelected ? String(localized: "detail.deselect_all") : String(localized: "detail.select_all")) {
                if allSelected { selected.subtract(selectable) } else { selected.formUnion(selectable) }
            }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.1), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            .disabled(selectable.isEmpty)
            Spacer()
            if !selected.isEmpty {
                Button(action: onDownload) {
                    Label("detail.download \(selected.count)", icon: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(FloatingBatchButton.badgeText)
                }
                .buttonStyle(.borderedProminent)
                .appTint()
                .controlSize(.small)
                .clipShape(Capsule())
            }
        }
    }
}

/// The same thumb-reach button for the downloaded-episodes list, where picking is for deleting.
struct FloatingDeleteButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        FloatingBatchButton(icon: "trash", tint: .red, count: count,
                            label: count > 0 ? String(localized: "library.delete_episodes \(count)") : String(localized: "common.delete"),
                            action: action)
    }
}

/// A round button with a count badge, sized and placed like `BookmarkButton`.
struct FloatingBatchButton: View {
    let icon: String
    let tint: Color
    let count: Int
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            IconView(icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(count > 0 ? tint : .secondary)
                .frame(width: 52, height: 52)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        // Primary on the page's own background: the accent is white in the dark
                        // theme, which made white digits on it invisible.
                        Text("\(count)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(Self.badgeText)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary, in: Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
                .shadow(color: .black.opacity(0.2), radius: 6, x: 0, y: 3)
        }
        .pressable()
        .disabled(count == 0)
        .accessibilityLabel(label)
    }

    fileprivate static var badgeText: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color.black
        #endif
    }
}

/// Sheet for toggling a title's collection membership and removing it from the library.
private struct LocalCollectionPickerSheet: View {
    let media: Media
    var localSource: LocalSource?
    @ObservedObject private var local = LocalLibraryManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showNewCollection = false
    @State private var newCollectionName = ""

    var body: some View {
        sheetBody.macGroupedForms()
    }

    @ViewBuilder private var sheetBody: some View {
        NavigationStack {
            Form {
                Section("library.collections") {
                    ForEach(local.collections) { collection in
                        Button {
                            let member = collection.mediaUniqueIds.contains(media.uniqueId)
                            local.setMembership(uniqueId: media.uniqueId, media: media,
                                                inCollection: collection.id, member: !member,
                                                localSource: localSource)
                        } label: {
                            HStack {
                                Text(collection.name).foregroundStyle(.primary)
                                Spacer()
                                if collection.mediaUniqueIds.contains(media.uniqueId) {
                                    IconView("checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                    Button {
                        showNewCollection = true
                    } label: {
                        Label("library.new_collection", icon: "plus")
                    }
                }
                Section {
                    Button(role: .destructive) {
                        local.remove(uniqueId: media.uniqueId)
                        dismiss()
                    } label: {
                        Label("library.remove_from_library", icon: "bookmark.slash")
                    }
                }
            }
            .softScrollEdges()
            .navigationTitle("library.add_to_collection")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.done") { dismiss() }
                }
            }
            .alert("library.new_collection", isPresented: $showNewCollection) {
                TextField("common.name", text: $newCollectionName)
                Button("library.create") {
                    let trimmed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newCollectionName = ""
                    guard !trimmed.isEmpty else { return }
                    let collection = local.createCollection(name: trimmed)
                    local.setMembership(uniqueId: media.uniqueId, media: media,
                                        inCollection: collection.id, member: true,
                                        localSource: localSource)
                }
                Button("common.cancel", role: .cancel) { newCollectionName = "" }
            }
        }
    }
}
