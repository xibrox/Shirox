import SwiftUI

/// A Jellyfin show's or film's page, laid out as the other detail pages are: Watch and Download, a
/// show's episodes by season, and the synopsis. What's watched is kept on the server.
struct JellyfinTitlePage: View {
    let title: JellyfinItem
    /// Presses Watch by itself once the page knows which episode is next.
    var startsWatching = false
    @State private var hasStartedWatching = false

    @State private var seasons: [JellyfinItem] = []
    @State private var selectedSeason: JellyfinItem?
    @State private var episodes: [JellyfinItem] = []
    /// The film as the server has it now, once it's been watched further.
    @State private var film: JellyfinItem?
    @State private var isLoading = false
    @State private var error: String?
    @State private var isReversed = false
    @State private var selectedTab = 0
    @State private var isPicking = false
    @State private var picked: Set<String> = []
    #if !os(tvOS)
    @ObservedObject private var downloads = DownloadManager.shared
    #endif
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isFilm: Bool { title.type == "Movie" }
    private var overview: String { title.overview ?? "" }
    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }

    /// What Watch plays: the film, or the episode stopped in, else the first not seen yet.
    private var next: JellyfinItem? {
        if isFilm { return film ?? title }
        return episodes.first { isStopped($0) } ?? episodes.first { $0.userData?.played != true } ?? episodes.first
    }

    private func isStopped(_ item: JellyfinItem) -> Bool {
        (item.userData?.playedPercentage ?? 0) > 1 && item.userData?.played != true
    }

    var body: some View {
        page
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ModuleWebsiteButton(trackers: webURL.map { [WebLink(name: "Jellyfin", url: $0)] } ?? [])
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // The full-screen page has Download right above its row of episodes.
                if isPicking && !usesFullScreen {
                    FloatingDownloadButton(count: picked.count, action: downloadPicked)
                        .padding(.trailing, 26)
                        .padding(.bottom, 12)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            #endif
            .onAppear { isReversed = EpisodeSortManager.shared.isReversed(for: "jellyfin_\(title.id)") }
            .onChangeOf(isReversed) { EpisodeSortManager.shared.setReversed($0, for: "jellyfin_\(title.id)") }
            .onReceive(NotificationCenter.default.publisher(for: JellyfinService.playbackStopped)) { _ in
                Task { await refresh() }
            }
            .task {
                if isFilm { await refresh() } else if seasons.isEmpty { await loadSeasons() }
                // Once: the page appears again when the player closes. Left meanwhile, it stays quiet.
                guard startsWatching, !hasStartedWatching, !Task.isCancelled, let next else { return }
                hasStartedWatching = true
                play(next)
            }
    }

    private var webURL: URL? {
        JellyfinAuthManager.shared.serverURL.flatMap { base in
            let root = base.absoluteString.hasSuffix("/") ? base.absoluteString : base.absoluteString + "/"
            return URL(string: "\(root)web/#/details?id=\(title.id)")
        }
    }

    @ViewBuilder private var page: some View {
        if usesFullScreen {
            #if !os(tvOS)
            fullScreenPage
                .toolbarBackgroundHidden()
                .modifier(DarkBars(isActive: true))
                .scrollAwareNavTitle(title.name)
            #endif
        } else {
            listPage
        }
    }

    // MARK: - Layouts

    #if !os(tvOS)
    private var fullScreenPage: some View {
        let tab = Binding(get: { isFilm ? 1 : selectedTab }, set: { selectedTab = $0 })
        let details = (id: 1, title: String(localized: "library.details"))
        return FullScreenDetail(
            title: title.name,
            facts: [title.communityRating.map { String(format: "%.1f", $0) }, title.productionYear.map(String.init)].compactMap { $0 },
            synopsis: overview,
            imageURL: JellyfinService.shared.imageURL(for: title, maxHeight: 1_400)?.absoluteString ?? "",
            wideImageURL: JellyfinService.shared.backdropURL(for: title)?.absoluteString,
            space: "jellyfinTitle",
            onMore: isFilm ? nil : { withAnimation(.easeInOut(duration: 0.22)) { selectedTab = 1 } }
        ) {
            actionRow
        } content: {
            FullScreenTabs(tabs: isFilm ? [details] : [(id: 0, title: String(localized: "common.episodes")), details], selection: tab) {
                if tab.wrappedValue == 0 {
                    FullScreenOptionButton(icon: "arrow.up", label: orderLabel, turned: isReversed) { isReversed.toggle() }
                }
            }
            if tab.wrappedValue == 0 {
                episodesSection
                    .padding(.horizontal, FullScreenMetrics.margin - 16)
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    FullScreenGenres(genres: title.genres ?? [])
                    MediaDetailsContent(aniListID: nil, synopsis: overview)
                }
                .padding(.horizontal, FullScreenMetrics.margin)
            }
        }
        .ignoresSafeArea(edges: .top)
    }
    #endif

    private var listPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .bottom, spacing: 14) {
                    CachedAsyncImage(urlString: JellyfinService.shared.imageURL(for: title)?.absoluteString ?? "")
                        .frame(width: 110, height: 165)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title.name).font(.title3.weight(.bold)).lineLimit(3)
                        HStack(spacing: 12) {
                            if let rating = title.communityRating { Text(String(format: "%.1f", rating)) }
                            if let year = title.productionYear { Text(String(year)) }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                if !overview.isEmpty { SynopsisSection(text: overview) }
                actionRow
                    #if os(macOS)
                    .frame(maxWidth: 520, alignment: .leading)
                    #endif
                    .padding(.horizontal, 16)
                if !isFilm { episodesSection }
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .softScrollEdges()
        .navigationTitle(title.name)
    }

    private var orderLabel: String {
        isReversed ? String(localized: "detail.newest_episodes_first_show_oldest")
                   : String(localized: "detail.oldest_episodes_first_show_newest")
    }

    // MARK: - Watch and download

    private var actionRow: some View {
        HStack(spacing: 10) {
            if let next { watchButton(next) }
            #if !os(tvOS)
            if isFilm {
                let taken = isDownloaded(title)
                circleButton(taken ? "checkmark" : "arrow.down", label: String(localized: "library.download")) { download([title]) }
                    .disabled(taken)
            } else if !episodes.isEmpty {
                circleButton(isPicking ? "xmark" : "arrow.down",
                             label: isPicking ? String(localized: "detail.stop_picking_episodes")
                                              : String(localized: "detail.pick_episodes_to_download")) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        isPicking.toggle()
                        picked.removeAll()
                        if isPicking { selectedTab = 0 }
                    }
                }
            }
            #endif
        }
    }

    private func watchButton(_ item: JellyfinItem) -> some View {
        Button { play(item) } label: {
            HStack(spacing: 10) {
                IconView("play.fill").font(.system(size: 13, weight: .bold))
                Text(watchLabel(item)).font(.system(size: 15, weight: .bold))
            }
            .frame(maxWidth: .infinity)
            .watchCapsule()
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .contextMenu {
            if item.userData?.played == true {
                Button { mark(item, played: false) } label: { Label("detail.mark_as_unwatched", icon: "xmark.circle") }
            } else {
                Button { mark(item, played: true) } label: { Label("detail.mark_as_watched", icon: "checkmark.circle") }
            }
            if isStopped(item) {
                Divider()
                Button(role: .destructive) { mark(item, played: false) } label: {
                    Label("detail.reset_progress", icon: "arrow.counterclockwise")
                }
            }
        }
    }

    private func watchLabel(_ item: JellyfinItem) -> String {
        if isFilm {
            return isStopped(item) ? String(localized: "detail.continue_movie") : String(localized: "detail.watch_movie")
        }
        guard let number = item.indexNumber else { return String(localized: "shared.play") }
        return isStopped(item) ? String(localized: "detail.continue_ep \(number)") : String(localized: "detail.watch_ep \(number)")
    }

    private func circleButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 46, height: 46)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Episodes

    @ViewBuilder private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { season in
                            seasonPill(season)
                        }
                    }
                    .padding(.leading, 16)
                }
                if !usesFullScreen {
                    Button { isReversed.toggle() } label: {
                        IconView("arrow.up").font(.title3).rotationEffect(.degrees(isReversed ? 180 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(orderLabel)
                }
                if let selectedSeason { seasonMenu(selectedSeason) }
            }
            .padding(.trailing, 16)

            let shown = isReversed ? episodes.reversed() : episodes
            #if !os(tvOS)
            if isPicking {
                EpisodeSelectionBar(selectable: shown.filter { !isDownloaded($0) }.map(\.id), selected: $picked, onDownload: downloadPicked)
                    .padding(.horizontal, 16)
            }
            #endif
            if let error {
                HStack(spacing: 14) {
                    Text(error).foregroundStyle(.secondary)
                    Button("common.retry") { retry() }
                }
                .font(.subheadline)
                .padding(.horizontal, 16)
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
            } else if usesFullScreen {
                #if !os(tvOS)
                CinematicShelf(items: shown, initialIndex: shown.firstIndex { $0.id == next?.id }) { episode in
                    episodeItem(episode, style: .card)
                        .frame(width: FullScreenMetrics.episodeCardWidth)
                }
                .id("\(selectedSeason?.id ?? "")-\(isReversed)")
                .padding(.horizontal, 16 - FullScreenMetrics.margin)
                #endif
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(shown) { episodeItem($0, style: .row) }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func seasonPill(_ season: JellyfinItem) -> some View {
        let selected = selectedSeason?.id == season.id
        return Button { select(season) } label: {
            Text(season.name)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(selected ? Color.primary.opacity(0.12) : Color.secondary.opacity(0.08)))
                .foregroundStyle(selected ? Color.primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func seasonMenu(_ season: JellyfinItem) -> some View {
        Menu {
            Button("library.mark_season_watched") { mark(season, played: true) }
            Button("library.un_mark_season", role: .destructive) { mark(season, played: false) }
        } label: {
            IconView("ellipsis.circle").font(.title3)
        }
        .accessibilityLabel(season.name)
    }

    private func episodeItem(_ episode: JellyfinItem, style: ThumbnailEpisodeRow.Style) -> some View {
        ThumbnailEpisodeRow(
            number: episode.indexNumber ?? 0,
            thumbnail: JellyfinService.shared.imageURL(for: episode, maxHeight: 320)?.absoluteString,
            title: episode.name,
            episodeDescription: episode.overview,
            progress: progress(of: episode),
            onTap: { isPicking ? pick(episode) : play(episode) },
            onMarkWatched: { mark(episode, played: true) },
            onMarkUnwatched: { mark(episode, played: false) },
            onResetProgress: isStopped(episode) ? { mark(episode, played: false) } : nil,
            onDownload: downloadAction(for: episode),
            onDeleteDownload: deleteDownloadAction(for: episode),
            downloadedFile: downloadedFile(for: episode),
            isSelectionMode: isPicking,
            isSelected: picked.contains(episode.id),
            downloadState: downloadState(for: episode),
            style: style)
    }

    private func progress(of episode: JellyfinItem) -> Double? {
        if episode.userData?.played == true { return 1 }
        return isStopped(episode) ? (episode.userData?.playedPercentage ?? 0) / 100 : nil
    }

    // MARK: - Downloads

    #if os(tvOS)
    private func pick(_ episode: JellyfinItem) {}
    private func downloadAction(for item: JellyfinItem) -> (() -> Void)? { nil }
    private func deleteDownloadAction(for item: JellyfinItem) -> (() -> Void)? { nil }
    private func downloadedFile(for item: JellyfinItem) -> URL? { nil }
    private func downloadState(for item: JellyfinItem) -> DownloadState? { nil }
    #else
    private func downloadedItem(_ item: JellyfinItem) -> DownloadItem? {
        downloads.items.first { $0.episodeHref == item.id }
    }

    /// On the device, or on its way there.
    private func isDownloaded(_ item: JellyfinItem) -> Bool {
        let state = downloadedItem(item)?.state
        return state == .completed || state == .downloading || state == .pending
    }

    private func pick(_ episode: JellyfinItem) {
        guard !isDownloaded(episode) else { return }
        if picked.contains(episode.id) { picked.remove(episode.id) } else { picked.insert(episode.id) }
    }

    private func download(_ items: [JellyfinItem]) {
        Task { await JellyfinPlaybackCoordinator.shared.download(items) }
    }

    private func downloadPicked() {
        download(episodes.filter { picked.contains($0.id) })
        withAnimation { isPicking = false }
        picked.removeAll()
    }

    private func downloadAction(for item: JellyfinItem) -> (() -> Void)? { { download([item]) } }

    private func deleteDownloadAction(for item: JellyfinItem) -> (() -> Void)? {
        guard let download = downloadedItem(item), download.state == .completed else { return nil }
        return { DownloadManager.shared.remove(download) }
    }

    private func downloadedFile(for item: JellyfinItem) -> URL? {
        downloadedItem(item).flatMap(downloads.fileURL(for:))
    }

    private func downloadState(for item: JellyfinItem) -> DownloadState? { downloadedItem(item)?.state }
    #endif

    // MARK: - Playing and marking

    private func play(_ item: JellyfinItem) {
        Task { await JellyfinPlaybackCoordinator.shared.play(item: item) }
    }

    /// An episode, a film or a whole season.
    private func mark(_ item: JellyfinItem, played: Bool) {
        Task {
            do {
                try await JellyfinService.shared.setPlayed(played, itemId: item.id)
                await refresh()
            } catch {
                ToastManager.shared.show(message: String(localized: "jellyfin.couldnt_reach_the_server_check"), type: .error)
            }
        }
    }

    // MARK: - Loading

    private func select(_ season: JellyfinItem) {
        selectedSeason = season
        // What's picked belongs to the season it was picked in.
        picked.removeAll()
        Task { await loadEpisodes(season) }
    }

    private func retry() {
        Task {
            if let selectedSeason { await loadEpisodes(selectedSeason) } else { await loadSeasons() }
        }
    }

    /// What's watched, asked for again without the page going blank.
    private func refresh() async {
        if isFilm {
            if let fresh = try? await JellyfinService.shared.item(id: title.id) { film = fresh }
        } else if let season = selectedSeason,
                  let fresh = try? await JellyfinService.shared.episodes(seriesId: title.id, seasonId: season.id),
                  selectedSeason?.id == season.id {
            episodes = fresh
        }
    }

    private func loadSeasons() async {
        isLoading = true; error = nil
        do {
            seasons = try await JellyfinService.shared.seasons(seriesId: title.id)
            // Specials come first on the server; the page opens on the first season not finished.
            let regular = seasons.filter { $0.indexNumber != 0 }
            if let first = regular.first(where: { $0.userData?.played != true }) ?? regular.first ?? seasons.first {
                selectedSeason = first
                await loadEpisodes(first)
            } else {
                isLoading = false
            }
        } catch {
            self.error = String(localized: "jellyfin.couldnt_load_seasons")
            isLoading = false
        }
    }

    private func loadEpisodes(_ season: JellyfinItem) async {
        isLoading = true; error = nil
        do {
            let loaded = try await JellyfinService.shared.episodes(seriesId: title.id, seasonId: season.id)
            // Another season was picked meanwhile; its own load goes on.
            guard selectedSeason?.id == season.id else { return }
            episodes = loaded
        } catch {
            guard selectedSeason?.id == season.id else { return }
            self.error = String(localized: "jellyfin.couldnt_load_episodes")
        }
        isLoading = false
    }
}
