import Combine
import SwiftUI

/// What the Search tab shows before you've typed anything.
///
/// The tab used to be blank until you searched, which is only useful if you already know what
/// you're looking for. This turns the same space into somewhere to browse: pick a genre, pick
/// an order, scroll. Typing still takes over, so nothing about searching changes.
///
/// Works on both trackers. The genre names are AniList's; MyAnimeList publishes the same set
/// under numeric ids and `DiscoverGenre.malID(for:)` translates, so the grid offers the same
/// vocabulary either way rather than changing shape with whichever account is signed in.
@MainActor
final class SearchBrowseViewModel: ObservableObject {
    @Published var genre: String?
    @Published var sort: DiscoverSort = .popular
    @Published private(set) var results: [Media] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var page = 1
    /// Who the grid's first page came from: the chosen tracker, or the next that answered. Further
    /// pages come from the same one, as another's second page has nothing to do with it.
    private var source: ProviderType?
    private var reachedEnd = false
    private var loadTask: Task<Void, Never>?

    /// Restarts the grid for the current genre and sort.
    func reload() {
        loadTask?.cancel()
        page = 1
        source = nil
        reachedEnd = false
        results = []
        errorMessage = nil
        isLoading = true
        loadTask = Task { await load() }
    }

    /// Fetches the next page when the grid nears its end. No-ops once exhausted.
    func loadMoreIfNeeded(currentItem: Media) {
        guard !isLoading, !reachedEnd,
              let index = results.firstIndex(where: { $0.id == currentItem.id }),
              index >= results.count - 6 else { return }
        isLoading = true
        loadTask = Task { await load() }
    }

    /// The callers set `isLoading`. A load that a newer one replaced leaves it alone: turning it off
    /// under the newer one showed "nothing came back" while the titles were on their way.
    private func load() async {
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let manager = ProviderManager.shared
            guard manager.primary != nil else {
                reachedEnd = true
                return
            }
            let mapped: [Media]
            if page > 1, let provider = manager.orderedProviders.first(where: { $0.providerType == source }) {
                mapped = try await provider.discover(genre: genre, sort: sort, page: page)
            } else {
                let genre = genre, sort = sort
                let answer = try await manager.call { provider -> (ProviderType, [Media]) in
                    let found = try await provider.discover(genre: genre, sort: sort, page: 1)
                    // The whole catalogue is never empty: the service is unwell, so ask the next.
                    if found.isEmpty, genre == nil { throw ProviderError.serverError(503) }
                    return (provider.providerType, found)
                }
                mapped = answer.1
                guard !Task.isCancelled else { return }
                source = answer.0
            }
            guard !Task.isCancelled else { return }
            if mapped.isEmpty {
                reachedEnd = true
                return
            }
            // A genre change can land mid-flight; de-duplicate rather than showing a title twice.
            let known = Set(results.map(\.id))
            results.append(contentsOf: mapped.filter { !known.contains($0.id) })
            page += 1
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct SearchBrowseView: View {
    @StateObject private var vm = SearchBrowseViewModel()
    @Environment(\.usesFullScreenGrid) private var isFullScreen
    let columns: [GridItem]
    /// Previous searches, newest first. Shown above the grid rather than on a screen of their
    /// own: as a full-height list they replaced everything else, so once you had searched even
    /// once there was no way back to browsing.
    var recentSearches: [String] = []
    var onSelectRecent: (String) -> Void = { _ in }
    var onDeleteRecent: (String) -> Void = { _ in }
    var onClearRecents: () -> Void = {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12, pinnedViews: []) {
                if !recentSearches.isEmpty { recents }
                filters

                if let errorMessage = vm.errorMessage, vm.results.isEmpty {
                    ContentUnavailableView(
                        "common.couldnt_load",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    .padding(.top, 40)
                } else if vm.results.isEmpty && vm.isLoading {
                    CardGridLoading()
                        .padding(.top, isFullScreen ? 0 : 60)
                } else if vm.results.isEmpty {
                    // Distinguish the two very different reasons the grid can be empty: a genre
                    // nobody matched, versus nothing coming back at all — which is never a real
                    // answer when no genre is applied.
                    ContentUnavailableView(
                        LocalizedStringKey(vm.genre.map { String(localized: "search.no_genre_anime \($0)") } ?? String(localized: "search.nothing_came_back")),
                        systemImage: vm.genre == nil ? "antenna.radiowaves.left.and.right.slash" : "square.stack.3d.up.slash",
                        description: Text(vm.genre == nil
                                          ? String(localized: "search.the_catalogue_didnt_respond_try")
                                          : String(localized: "search.nothing_matched_in_this_ordering"))
                    )
                    .padding(.top, 40)
                } else {
                    grid
                }
            }
            .padding(.top, 4)
        }
        // In the middle of a page of filters, not a page of its own.
        .environment(\.usesFullScreenStates, false)
        .fullScreenGridGround(vm.results.first?.coverImage.thumb)
        .task { if vm.results.isEmpty { vm.reload() } }
    }

    // MARK: - Recent searches

    private var recents: some View {
        RecentSearchesRow(queries: recentSearches, onSelect: onSelectRecent,
                          onDelete: onDeleteRecent, onClear: onClearRecents)
    }

    // MARK: - Filters

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if isFullScreen {
                    WallListMenu(name: vm.sort.title) { sortPicker }
                } else {
                    HStack {
                        Text("search.browse")
                            .font(.title3.weight(.bold))
                        Spacer()
                        sortMenu
                    }
                }
            }
            .cardGridMargin()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    genreChip(title: String(localized: "common.all"), value: nil)
                    ForEach(DiscoverGenre.all, id: \.self) { name in
                        genreChip(title: name, value: name)
                    }
                }
                .cardGridMargin()
            }
        }
    }

    private var sortPicker: some View {
        Picker("search.sort", selection: Binding(
            get: { vm.sort },
            set: { vm.sort = $0; vm.reload() }
        )) {
            ForEach(DiscoverSort.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        // The menu's own rows, not a menu in it.
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private var sortMenu: some View {
        Menu { sortPicker } label: {
            HStack(spacing: 4) {
                Text(vm.sort.title)
                    .font(.subheadline.weight(.semibold))
                IconView("chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.12), in: Capsule())
        }
    }

    private func genreChip(title: String, value: String?) -> some View {
        FilterChip(title: title, selected: vm.genre == value) {
            guard vm.genre != value else { return }
            vm.genre = value
            vm.reload()
        }
    }

    // MARK: - Grid

    @ViewBuilder
    private var grid: some View {
        CardGrid(columns: columns) {
            ForEach(vm.results) { media in
                CardLink {
                    AniListDetailView(mediaId: media.id, preloadedMedia: media)
                } card: {
                    AniListCardView(media: media)
                }
                .onAppear { vm.loadMoreIfNeeded(currentItem: media) }
            }
        }
        .padding(.top, 4)

        if vm.isLoading && !vm.results.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }
}

/// Recent searches as a row of chips, above a browse grid. Long-press removes one.
struct RecentSearchesRow: View {
    let queries: [String]
    let onSelect: (String) -> Void
    let onDelete: (String) -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("search.recent")
                    .font(.title3.weight(.bold))
                Spacer()
                Button("search.clear", action: onClear)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .cardGridMargin()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(queries, id: \.self) { query in
                        Button { onSelect(query) } label: {
                            HStack(spacing: 6) {
                                IconView("clock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(query)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        // Swipe-to-delete needs a List, which is what cost the browse grid its
                        // place. Long-press does the same job here.
                        .contextMenu {
                            Button(role: .destructive) { onDelete(query) } label: {
                                Label("common.remove", icon: "trash")
                            }
                        }
                    }
                }
                .cardGridMargin()
            }
        }
    }
}

/// A capsule that shows whether its filter is on.
struct FilterChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.usesFullScreenGrid) private var isFullScreen

    private var platformBackground: Color {
        #if os(iOS)
        Color(UIColor.systemBackground)
        #elseif os(tvOS)
        Color.clear
        #else
        Color(NSColor.windowBackgroundColor)
        #endif
    }

    var body: some View {
        if isFullScreen {
            ListPill(title: title, isSelected: selected, action: action)
        } else {
            Button(action: action) { capsule }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var capsule: some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(selected ? AnyShapeStyle(platformBackground) : AnyShapeStyle(Color.primary))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(selected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.secondary.opacity(0.12)),
                        in: Capsule())
    }
}
