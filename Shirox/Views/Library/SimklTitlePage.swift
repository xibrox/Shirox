import SwiftUI

/// A Simkl TV show's or movie's page, in the anime page's layout: hero, chips, synopsis, a big
/// Watch/Continue button, and for a show its seasons as the anime page's episode rows. Playing
/// goes through the module picker; finishing marks it on Simkl (`SimklPlayTracker`).
struct SimklTitlePage: View {
    let simklID: Int
    let kind: MediaKind
    /// Shown while the catalog loads — a row's or search result's title and poster.
    let seedTitle: String
    let seedPosterURL: String?
    /// Presses Watch by itself once the page knows which episode is next.
    var startsWatching = false
    @State private var hasStartedWatching = false

    @ObservedObject private var continueWatching = ContinueWatchingManager.shared
    #if !os(tvOS)
    @ObservedObject private var downloads = DownloadManager.shared
    #endif
    @State private var details: SimklTitleDetails?
    @State private var detailsFailed = false
    @State private var episodes: [SimklEpisode] = []
    @State private var entry: LibraryEntry?
    @State private var season: Int?
    @State private var showsSpecials = false
    @State private var editing: LibraryEntry?
    /// The edit button its sheet grows out of.
    @Namespace private var editZoom
    @State private var busy = false
    @State private var isReversed = false
    @State private var confirmsReset = false
    // Picking episodes of the season shown, to download.
    @State private var isPicking = false
    @State private var picked: Set<Int> = []
    #if !os(tvOS)
    @State private var batch: BatchRequest?
    #endif
    @State private var message: String?
    @State private var leadingInset: CGFloat = 0
    @State private var selectedTab = 0
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    // Playing: the picker, then — when it offers several streams — the stream choice.
    @State private var picker: PlayRequest?
    @State private var choice: StreamChoice?
    @State private var pending: PendingPlay?

    private static let scrollSpace = "simklHeroScroll"
    private var service: SimklLibraryService { .shared }
    private var title: String { details?.title ?? seedTitle }
    private var posterURL: String? { details?.posterURL ?? seedPosterURL }
    private var simklURL: URL? { URL(string: "https://simkl.com/\(kind == .movie ? "movies" : kind == .anime ? "anime" : "tv")/\(simklID)") }

    private var watched: Set<SimklEpisodeRef> {
        SimklEpisodePlanner.watched(status: entry?.status ?? .planning, recorded: entry?.watchedEpisodes,
                                    episodes: episodes)
    }

    /// The latest unfinished Continue Watching item for this title.
    private var resumeItem: ContinueWatchingItem? {
        continueWatching.items
            .filter { $0.simklTitle?.simklID == simklID && $0.totalSeconds > 0 && $0.watchedSeconds / $0.totalSeconds < 0.9 }
            .max { $0.lastWatchedAt < $1.lastWatchedAt }
    }

    private var resumeEpisode: SimklEpisodeRef? {
        guard let item = resumeItem, let season = item.simklTitle?.season else { return nil }
        return SimklPlayNumbering.episode(season: season, number: item.episodeNumber, in: episodes)
    }

    var body: some View {
        page
        .observeSafeAreaLeading($leadingInset)
        #if os(iOS)
        .ignoresSafeArea(edges: DetailLayoutSetting.usesCinematic(enabled: usesFullScreen, horizontalSizeClass: horizontalSizeClass) ? [] : [.top, .leading])
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundHidden()
        #endif
        #if !os(tvOS)
        .modifier(DarkBars(isActive: usesFullScreen))
        #endif
        .scrollAwareNavTitle(title)
        .overlay(alignment: .bottomTrailing) { floatingButton }
        #if !os(tvOS)
        .toolbar { toolbarContent }
        #endif
        .onAppear { isReversed = EpisodeSortManager.shared.isReversed(for: "simkl_\(simklID)") }
        .onChangeOf(isReversed) { EpisodeSortManager.shared.setReversed($0, for: "simkl_\(simklID)") }
        // What's picked belongs to the season it was picked in.
        .onChangeOf(season) { _ in picked.removeAll() }
        .alert("detail.reset_progress", isPresented: $confirmsReset) {
            Button("common.reset", role: .destructive) {
                for item in continueWatching.items where item.simklTitle?.simklID == simklID { continueWatching.remove(item) }
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("simkl.reset_progress_note \(title)")
        }
        #if !os(tvOS)
        .adaptiveSheet(item: $batch) { request in
            BatchDownloadModulePickerView(
                mediaId: nil,
                animeTitle: request.title,
                episodeNumbers: request.numbers,
                imageUrl: posterURL ?? "",
                seasonNumbering: request.numbering,
                onDismiss: {
                    batch = nil
                    isPicking = false
                    picked.removeAll()
                })
                .environmentObject(ModuleManager.shared)
        }
        #endif
        .task {
            await load()
            // Once: the page appears again when the player closes. Left meanwhile, it stays quiet.
            guard startsWatching, !hasStartedWatching, !Task.isCancelled else { return }
            hasStartedWatching = true
            watch()
        }
        .adaptiveSheet(item: $editing) { entry in
            SimklTitleEditSheet(entry: entry, kind: kind) { reloadEntry() }
                .zoomingOut(of: "edit", in: editZoom)
        }
        .adaptiveSheet(item: $picker, onDismiss: presentAfterPicker) { request in
            ModuleStreamPickerView(
                mediaId: nil,
                animeTitle: request.searchTitle,
                episodeNumber: request.play.number,
                seasonNumbering: request.play.seasonNumbering,
                isDownload: request.download,
                onDismiss: { picker = nil },
                onStreamsLoaded: { streams, selected, showHref, count, episodeHref in
                    streamsLoaded(streams, selected: selected, request: request.play,
                                  href: showHref, episodeHref: episodeHref, count: count, download: request.download)
                }
            )
            .environmentObject(ModuleManager.shared)
        }
        .adaptiveSheet(item: $choice, onDismiss: presentPending) { choice in
            AniListStreamResultSheet(
                episodeNumber: choice.play.request.number,
                streams: choice.play.streams,
                onDismiss: { self.choice = nil },
                onSelect: { stream in
                    let play = PendingPlay(stream: stream, streams: choice.play.streams, request: choice.play.request,
                                           href: choice.play.href, episodeHref: choice.play.episodeHref,
                                           count: choice.play.count)
                    if choice.download {
                        download(play)
                    } else {
                        pending = play
                    }
                    self.choice = nil
                })
        }
    }

    /// The title as the app's own library keeps it.
    private var bookmarkMedia: Media {
        SimklTitleReads.titleMedia(simklID: simklID, kind: kind, title: title, posterURL: posterURL,
                                   year: details?.year, runtime: details?.runtime,
                                   episodes: kind.hasSimklEpisodes ? details?.totalEpisodes : nil)
    }

    /// Save, as on the anime page; the download button while episodes are being picked.
    private var floatingButton: some View {
        Group {
            #if !os(tvOS)
            // The full-screen page has Download right above its row of episodes.
            if isPicking && !usesFullScreen {
                FloatingDownloadButton(count: picked.count, action: startBatch)
                    .transition(.scale.combined(with: .opacity))
            } else {
                #if os(iOS)
                if !usesFullScreen { BookmarkButton(media: bookmarkMedia) }
                #endif
            }
            #else
            BookmarkButton(media: bookmarkMedia)
            #endif
        }
        #if os(iOS)
        .padding(.trailing, 26)
        .padding(.bottom, 12)
        #else
        .padding(.trailing, 16)
        .padding(.bottom, 24)
        #endif
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isPicking)
    }

    #if !os(tvOS)
    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            // The module this was last watched with, and Simkl.
            ModuleWebsiteButton(href: lastPlayed?.detailHref, moduleId: lastPlayed?.moduleId,
                                trackers: simklURL.map { [WebLink(name: "Simkl", url: $0)] } ?? [])
        }
        ToolbarItem(placement: .primaryAction) {
            #if os(macOS)
            BookmarkButton(media: bookmarkMedia, style: .toolbar)
            #else
            if usesFullScreen { BookmarkButton(media: bookmarkMedia, style: .toolbar) }
            #endif
        }
    }

    private var lastPlayed: ContinueWatchingItem? {
        continueWatching.items.filter { $0.simklTitle?.simklID == simklID && $0.detailHref != nil }
            .max { $0.lastWatchedAt < $1.lastWatchedAt }
    }
    #endif

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }

    @ViewBuilder private var page: some View {
        if usesFullScreen {
            #if !os(tvOS)
            fullScreenContent
            #endif
        } else {
            listPage
        }
    }

    #if !os(tvOS)
    /// The new design's page: artwork, title and Watch on the first screen, then the episodes and
    /// details as tabs.
    private var fullScreenContent: some View {
        let hasEpisodes = kind.hasSimklEpisodes
        let tab = Binding(get: { hasEpisodes ? selectedTab : 1 }, set: { selectedTab = $0 })
        let tabs = [(id: 0, title: String(localized: "common.episodes")), (id: 1, title: String(localized: "library.details"))]
        return FullScreenDetail(
            title: title,
            facts: [details?.rating.map { String(format: "%.1f", $0) }, details?.status?.capitalized, details?.year.map(String.init)]
                .compactMap { $0 },
            synopsis: details?.overview ?? "",
            // Simkl's posters are too small to fill a screen; its fanart does, cropped.
            imageURL: details?.fanartURL ?? posterURL ?? "",
            media: bookmarkMedia,
            space: Self.scrollSpace,
            onMore: hasEpisodes ? { withAnimation(.easeInOut(duration: 0.22)) { selectedTab = 1 } } : nil
        ) {
            VStack(alignment: .leading, spacing: 12) {
                actionRow
                entryLine
            }
        } content: {
            FullScreenTabs(tabs: hasEpisodes ? tabs : [tabs[1]], selection: tab) {
                if tab.wrappedValue == 0 { episodeOptions }
            }
            if detailsFailed {
                HStack {
                    Text("library.couldnt_load_the_details").foregroundStyle(.secondary)
                    Button("common.retry") { Task { await load() } }
                }
                .font(.subheadline)
                .padding(.horizontal, FullScreenMetrics.margin)
            }
            if tab.wrappedValue == 0 {
                episodesSection
                    .padding(.horizontal, FullScreenMetrics.margin - 16)
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    FullScreenGenres(genres: details?.genres ?? [])
                    MediaDetailsContent(aniListID: nil, synopsis: details?.overview ?? "")
                }
                .padding(.horizontal, FullScreenMetrics.margin)
            }
        }
    }
    #endif

    private var listPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 0) {
                    genres
                    if let overview = details?.overview, !overview.isEmpty {
                        SynopsisSection(text: overview)
                            .padding(.top, 16)
                    } else if detailsFailed {
                        HStack {
                            Text("library.couldnt_load_the_details").foregroundStyle(.secondary)
                            Button("common.retry") { Task { await load() } }
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                    }
                    actionRow
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 8)
                    entryLine
                        .padding(.horizontal, 16)
                    if kind.hasSimklEpisodes { episodesSection }
                }
                .padding(.leading, leadingInset)
                .padding(.bottom, 32)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .softScrollEdges([.bottom, .leading, .trailing])
        .hideScrollEdgeEffect(.top)
        .coordinateSpace(name: Self.scrollSpace)
    }

    // MARK: - Hero (as AniListDetailView.heroSection)

    private var hero: some View {
        #if os(iOS)
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        #else
        let isIPad = false
        #endif
        let baseHeight: CGFloat = isIPad ? 500 : 420
        return ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                let scrollY = proxy.frame(in: .named(Self.scrollSpace)).minY
                // Stretch from the first point of the pull, by the whole distance.
                let isPullingDown = scrollY > 0
                let scale = isPullingDown ? 1.0 + scrollY / max(baseHeight, 1) : 1.0
                CachedAsyncImage(urlString: details?.fanartURL ?? posterURL ?? "")
                    .frame(width: proxy.size.width, height: baseHeight)
                    .clipped()
                    .scaleEffect(scale, anchor: .bottom)
            }
            .frame(height: baseHeight)

            CurvedGradientShadow(height: 350, color: .adaptiveSystemBackground, style: .subtle)

            HStack(alignment: .bottom, spacing: 14) {
                CachedAsyncImage(urlString: posterURL ?? "")
                    .frame(width: 110, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .glassChrome(RoundedRectangle(cornerRadius: 12), enabled: true, off: Color.clear)
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                    .expandablePoster {
                        CachedAsyncImage(urlString: posterURL ?? "")
                    }

                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .lineLimit(3)
                        .heroTitleAnchor(in: Self.scrollSpace)
                    HStack(spacing: 8) {
                        if let rating = details?.rating {
                            chip {
                                HStack(spacing: 4) {
                                    IconView("star.fill").font(.caption2.weight(.bold))
                                    Text(String(format: "%.1f", rating)).font(.caption2.weight(.bold))
                                }
                            }
                        }
                        if let status = details?.status {
                            chip { Text(status.capitalized).font(.caption2).fontWeight(.semibold) }
                        }
                        if let year = details?.year {
                            chip { Text(String(year)).font(.caption2.weight(.medium)) }
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.leading, leadingInset)
            .padding(.bottom, 20)
        }
    }

    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.primary.opacity(0.1), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
    }

    // MARK: - Genres (as AniListDetailView.metadataSection)

    @ViewBuilder
    private var genres: some View {
        if let genres = details?.genres, !genres.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(genres.prefix(6), id: \.self) { genre in
                        Text(genre)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
    }

    // MARK: - Watch, edit, add

    private var actionRow: some View {
        HStack(spacing: 10) {
            watchButton
            #if !os(tvOS)
            downloadButton
            #endif
            if let entry {
                circleButton(systemImage: "square.and.pencil") { editing = entry }
                    .zoomSource("edit", in: editZoom, cornerRadius: 23)
            } else if SimklAuthManager.shared.isLoggedIn {
                Menu {
                    ForEach(LibrarySource.simkl.statuses(in: MediaListStatus.allCases, for: kind)) { status in
                        Button(status.displayName) { Task { await save(status: status, plan: nil) } }
                    }
                } label: {
                    circleLabel(systemImage: "plus")
                }
                .disabled(busy)
            }
        }
    }

    #if !os(tvOS)
    /// Picks episodes to download; a film has only itself.
    @ViewBuilder private var downloadButton: some View {
        if kind == .movie {
            let state = downloadedItem(number: 1, title: title)?.state
            let taken = state == .completed || state == .downloading || state == .pending
            circleButton(systemImage: taken ? "checkmark" : "arrow.down") { picker = movieRequest(download: true) }
                .disabled(taken)
                .accessibilityLabel("library.download")
        } else if !episodes.isEmpty {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    isPicking.toggle()
                    picked.removeAll()
                    if isPicking {
                        selectedTab = 0
                        showsSpecials = false
                    }
                }
            } label: {
                circleLabel(systemImage: isPicking ? "xmark" : "arrow.down")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPicking ? String(localized: "detail.stop_picking_episodes")
                                          : String(localized: "detail.pick_episodes_to_download"))
        }
    }
    #endif

    /// The order of the episodes, and forgetting where the show was stopped.
    @ViewBuilder private var episodeOptions: some View {
        let order = isReversed ? String(localized: "detail.newest_episodes_first_show_oldest")
                               : String(localized: "detail.oldest_episodes_first_show_newest")
        let hasProgress = continueWatching.items.contains { $0.simklTitle?.simklID == simklID }
        if usesFullScreen {
            #if !os(tvOS)
            if hasProgress {
                FullScreenOptionButton(icon: "arrow.counterclockwise", label: String(localized: "detail.reset_progress")) { confirmsReset = true }
            }
            FullScreenOptionButton(icon: "arrow.up", label: order, turned: isReversed) { isReversed.toggle() }
            #endif
        } else {
            if hasProgress {
                Button { confirmsReset = true } label: { IconView("arrow.counterclockwise").font(.title3) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("detail.reset_progress")
            }
            Button { isReversed.toggle() } label: {
                IconView("arrow.up").font(.title3).rotationEffect(.degrees(isReversed ? 180 : 0))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(order)
        }
    }

    /// The episode Watch plays, none for a movie, and whether it was started.
    private var nextToWatch: (target: SimklEpisodeRef?, resuming: Bool) {
        if kind == .movie { return (nil, resumeItem != nil) }
        let target = SimklWatchTarget.episode(resume: resumeEpisode, watched: watched, episodes: episodes)
        return (target, resumeEpisode != nil && resumeEpisode == target)
    }

    private func watch() {
        let (target, resuming) = nextToWatch
        if resuming, let resumeItem, !resumeItem.streamUrl.isEmpty {
            ContinueWatchingResume.resume(resumeItem)
        } else {
            tap(target)
        }
    }

    /// As AniListDetailView.watchButton: a capsule that continues or starts the right episode.
    /// Continuing plays the saved stream from where it stopped, as Home's Continue Watching card
    /// does; it used to open the module picker for the episode afresh. Holding it offers what an
    /// episode row's menu does.
    private var watchButton: some View {
        let (target, resuming) = nextToWatch
        return Button(action: watch) {
            HStack(spacing: 10) {
                IconView("play.fill").font(.system(size: 13, weight: .bold))
                Text(SimklWatchTarget.label(kind: kind, episode: target, resuming: resuming))
                    .font(.system(size: 15, weight: .bold))
            }
            .frame(maxWidth: .infinity)
            .watchCapsule()
        }
        .buttonStyle(.plain)
        .disabled(kind.hasSimklEpisodes && target == nil)
        .contextMenu {
            if kind == .movie || target != nil {
                Button { play(target) } label: {
                    Label("detail.change_stream", icon: "arrow.triangle.2.circlepath")
                }
                #if !os(tvOS)
                Button { picker = target.map { playRequest(for: $0, download: true) } ?? movieRequest(download: true) } label: {
                    Label(kind == .movie ? "library.download" : "detail.download_episode", icon: "arrow.down.circle")
                }
                #endif
            }
            if let target {
                if watched.contains(target) {
                    Button { Task { await mark(target, watched: false) } } label: {
                        Label("detail.mark_as_unwatched", icon: "xmark.circle")
                    }
                } else {
                    Button { Task { await mark(target, watched: true) } } label: {
                        Label("detail.mark_as_watched", icon: "checkmark.circle")
                    }
                }
            }
            if resuming, let item = resumeItem {
                Divider()
                Button(role: .destructive) { ContinueWatchingManager.shared.remove(item) } label: {
                    Label("detail.reset_progress", icon: "arrow.counterclockwise")
                }
            }
        }
    }

    private func circleButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { circleLabel(systemImage: systemImage) }
            .buttonStyle(.plain)
    }

    private func circleLabel(systemImage: String) -> some View {
        IconView(systemImage)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 46, height: 46)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
    }

    /// Where the user is, their score, and the way out to Simkl.
    private var entryLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let entry {
                let progress = kind == .movie ? SimklTitleLabels.movieLine(entry.media) : SimklTitleLabels.showProgress(entry)
                Text(verbatim: [entry.status.displayName, progress, entry.score > 0 ? "\(Int(entry.score))/10" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Seasons and episodes

    @ViewBuilder
    private var episodesSection: some View {
        let seasons = SimklEpisodePlanner.regularSeasons(in: episodes)
        let specials = episodes.filter(\.isSpecial)
        if !seasons.isEmpty || !specials.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(seasons, id: \.self) { number in
                                seasonPill(String(localized: "common.season \(number)"), selected: !showsSpecials && season == number) {
                                    showsSpecials = false
                                    season = number
                                }
                            }
                            if !specials.isEmpty {
                                seasonPill(String(localized: "library.specials"), selected: showsSpecials) { showsSpecials = true }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    // The pill picked names the season there already.
                    if usesFullScreen, !showsSpecials, let season {
                        seasonMenu(season).padding(.horizontal, 16)
                    }
                }
                if showsSpecials {
                    Text("library.simkl_gives_specials_no_season")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                    ForEach(specials) { special in
                        Text(special.title ?? String(localized: "library.special"))
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                    }
                } else if let season {
                    if !usesFullScreen {
                        HStack {
                            Text("common.season \(season)").font(.title3.weight(.bold))
                            Spacer()
                            HStack(spacing: 18) {
                                episodeOptions
                                seasonMenu(season)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    let inOrder = episodes.filter { $0.ref?.season == season }
                    let shown = isReversed ? inOrder.reversed() : inOrder
                    #if !os(tvOS)
                    if isPicking {
                        EpisodeSelectionBar(selectable: shown.filter { $0.aired && !isDownloaded($0) }.compactMap { $0.ref?.episode },
                                            selected: $picked, onDownload: startBatch)
                            .padding(.horizontal, 16)
                    }
                    #endif
                    if usesFullScreen {
                        #if !os(tvOS)
                        CinematicShelf(items: shown, initialIndex: shown.firstIndex { $0.ref == upNext }) { episode in
                            episodeItem(episode, style: .card)
                                .frame(width: FullScreenMetrics.episodeCardWidth)
                        }
                        // Another season, or the other order, starts the row over.
                        .id("\(season)-\(isReversed)")
                        // From edge to edge, past the margin the page gives its lists.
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
            .padding(.top, usesFullScreen ? 0 : 12)
        }
    }

    /// The episode the Watch button plays, which the row of cards opens on.
    private var upNext: SimklEpisodeRef? {
        SimklWatchTarget.episode(resume: resumeEpisode, watched: watched, episodes: episodes)
    }

    @ViewBuilder
    private func episodeItem(_ episode: SimklEpisode, style: ThumbnailEpisodeRow.Style) -> some View {
        if let ref = episode.ref {
            ThumbnailEpisodeRow(
                number: ref.episode,
                thumbnail: episode.imageURL,
                title: episode.title,
                airdate: episode.date.map { String($0.prefix(10)) },
                episodeDescription: episode.overview,
                progress: progress(for: ref),
                onTap: { isPicking ? pick(episode) : tap(ref) },
                onMarkWatched: { Task { await mark(ref, watched: true) } },
                onMarkUnwatched: { Task { await mark(ref, watched: false) } },
                onResetProgress: resetProgress(for: ref),
                onDownload: downloadAction(for: ref),
                onDeleteDownload: deleteDownloadAction(for: ref),
                downloadedFile: downloadedFile(for: ref),
                onTryOtherStream: { play(ref) },
                isSelectionMode: isPicking,
                isSelected: picked.contains(ref.episode),
                downloadState: downloadState(for: ref),
                style: style)
            .opacity(episode.aired ? 1 : 0.5)
        }
    }

    private func seasonPill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(selected ? Color.primary.opacity(0.12) : Color.secondary.opacity(0.08)))
                .foregroundStyle(selected ? Color.primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func seasonMenu(_ number: Int) -> some View {
        Menu {
            Button("library.mark_season_watched") { Task { await changeSeason(number, marking: true) } }
            Button("library.un_mark_season", role: .destructive) { Task { await changeSeason(number, marking: false) } }
        } label: {
            IconView("ellipsis.circle").font(.title3)
        }
        .disabled(busy)
        .accessibilityLabel(Text("common.season \(number)"))
    }

    /// Watched on Simkl shows as complete; otherwise how far Continue Watching got.
    private func progress(for ref: SimklEpisodeRef) -> Double? {
        if watched.contains(ref) { return 1 }
        guard let item = continueWatchingItem(for: ref), item.totalSeconds > 0 else { return nil }
        return min(item.watchedSeconds / item.totalSeconds, 1)
    }

    private func continueWatchingItem(for ref: SimklEpisodeRef) -> ContinueWatchingItem? {
        continueWatching.items.first { item in
            guard item.simklTitle?.simklID == simklID, let season = item.simklTitle?.season else { return false }
            return SimklPlayNumbering.episode(season: season, number: item.episodeNumber, in: episodes) == ref
        }
    }

    /// Forgets how far the episode got here. A watched mark on Simkl stays; Mark as Unwatched
    /// clears that one.
    private func resetProgress(for ref: SimklEpisodeRef) -> (() -> Void)? {
        guard let item = continueWatchingItem(for: ref) else { return nil }
        return { continueWatching.remove(item) }
    }

    // MARK: - Downloading

    /// Downloads go through the same module picker as playing; tvOS has no downloads.
    private func downloadAction(for ref: SimklEpisodeRef) -> (() -> Void)? {
        #if os(tvOS)
        return nil
        #else
        return { picker = playRequest(for: ref, download: true) }
        #endif
    }

    private func deleteDownloadAction(for ref: SimklEpisodeRef) -> (() -> Void)? {
        #if os(tvOS)
        return nil
        #else
        guard let item = downloadedItem(for: ref), item.state == .completed else { return nil }
        return { DownloadManager.shared.remove(item) }
        #endif
    }

    /// The finished download's file, for Share and Show in Files.
    private func downloadedFile(for ref: SimklEpisodeRef) -> URL? {
        #if os(tvOS)
        return nil
        #else
        return downloadedItem(for: ref).flatMap(downloads.fileURL(for:))
        #endif
    }

    #if !os(tvOS)
    /// A Simkl title has no AniList id, so its downloads are found by the title they were
    /// saved under (the season's search title) and the season's own episode number.
    private func downloadedItem(for ref: SimklEpisodeRef) -> DownloadItem? {
        downloadedItem(number: ref.episode, title: SimklPlayNumbering.searchTitle(title, season: ref.season))
    }

    private func downloadedItem(number: Int, title: String) -> DownloadItem? {
        downloads.items.first { $0.aniListID == nil && $0.mediaTitle == title && $0.episodeNumber == number }
    }

    /// On the device, or on its way there.
    private func isDownloaded(_ episode: SimklEpisode) -> Bool {
        let state = episode.ref.flatMap(downloadedItem(for:))?.state
        return state == .completed || state == .downloading || state == .pending
    }

    private struct BatchRequest: Identifiable {
        let id = UUID()
        let title: String
        let numbers: [Int]
        let numbering: ModuleSeasonNumbering?
    }

    private func startBatch() {
        guard let season, !picked.isEmpty else { return }
        batch = BatchRequest(title: SimklPlayNumbering.searchTitle(title, season: season), numbers: picked.sorted(),
                             numbering: SimklPlayNumbering.numbering(for: season, in: episodes))
    }
    #endif

    private func pick(_ episode: SimklEpisode) {
        #if !os(tvOS)
        guard let number = episode.ref?.episode, episode.aired, !isDownloaded(episode) else { return }
        if picked.contains(number) { picked.remove(number) } else { picked.insert(number) }
        #endif
    }

    private func downloadState(for ref: SimklEpisodeRef) -> DownloadState? {
        #if os(tvOS)
        return nil
        #else
        return downloadedItem(for: ref)?.state
        #endif
    }

    private func download(_ play: PendingPlay) {
        #if !os(tvOS)
        let request = play.request
        let context = DownloadContext(
            mediaTitle: request.mediaTitle,
            episodeNumber: request.number,
            episodeTitle: nil,
            imageUrl: request.imageURL,
            aniListID: nil,
            moduleId: ModuleManager.shared.activeModule?.id,
            detailHref: play.href,
            episodeHref: play.episodeHref ?? "",
            streamTitle: play.stream.title,
            totalEpisodes: request.totalEpisodes)
        DownloadManager.shared.download(stream: play.stream, episodeHref: play.episodeHref ?? "", context: context)
        #endif
    }

    // MARK: - Playing

    private struct PlayRequest: Identifiable {
        let play: SimklPlayback.Request
        let searchTitle: String
        /// The streams found are downloaded instead of played.
        var download = false
        var id: String { "\(play.ref.simklID)-\(play.ref.season ?? 0)-\(play.number)-\(download)" }
    }

    private struct PendingPlay {
        let stream: StreamResult
        let streams: [StreamResult]
        let request: SimklPlayback.Request
        let href: String?
        let episodeHref: String?
        let count: Int?
    }

    private struct StreamChoice: Identifiable {
        let id = UUID()
        let play: PendingPlay
        var download = false
    }

    /// The episode (a movie, when nil) from the device if it's downloaded, else the stream it was
    /// stopped in, else the module picker — as the anime page's episodes do.
    private func tap(_ ref: SimklEpisodeRef?) {
        #if !os(tvOS)
        let item = ref.map(downloadedItem(for:)) ?? downloadedItem(number: 1, title: title)
        if kind == .movie || ref != nil, let item, item.state == .completed {
            DetailView.playDownloaded(item, simklTitle: SimklPlayRef(simklID: simklID, kind: kind, season: ref?.season))
            return
        }
        #endif
        if let ref, let stopped = continueWatchingItem(for: ref), !stopped.streamUrl.isEmpty {
            ContinueWatchingResume.resume(stopped)
        } else {
            play(ref)
        }
    }

    private func movieRequest(download: Bool = false) -> PlayRequest {
        PlayRequest(
            play: SimklPlayback.Request(
                ref: SimklPlayRef(simklID: simklID, kind: .movie, season: nil), number: 1,
                mediaTitle: title, imageURL: posterURL ?? "", thumbnailURL: details?.fanartURL,
                totalEpisodes: 1, isAiring: nil, seasonNumbering: nil),
            searchTitle: title,
            download: download)
    }

    /// Opens the module picker for a movie, or for an episode by its season's own number.
    private func play(_ episode: SimklEpisodeRef?) {
        if kind == .movie {
            picker = movieRequest()
            return
        }
        guard let episode else { return }
        picker = playRequest(for: episode)
    }

    private func playRequest(for episode: SimklEpisodeRef, download: Bool = false) -> PlayRequest {
        let searchTitle = SimklPlayNumbering.searchTitle(title, season: episode.season)
        return PlayRequest(
            play: SimklPlayback.Request(
                ref: SimklPlayRef(simklID: simklID, kind: kind, season: episode.season), number: episode.episode,
                mediaTitle: searchTitle, imageURL: posterURL ?? "",
                thumbnailURL: episodes.first { $0.ref == episode }?.imageURL,
                totalEpisodes: SimklPlayNumbering.seasonCount(episode.season, in: episodes),
                isAiring: details?.status == "airing",
                seasonNumbering: SimklPlayNumbering.numbering(for: episode.season, in: episodes)),
            searchTitle: searchTitle,
            download: download)
    }

    /// As AniListDetailViewModel.onStreamsLoaded: one stream (or one picked) plays once the picker
    /// has gone; several open the stream choice.
    private func streamsLoaded(_ streams: [StreamResult], selected: StreamResult?, request: SimklPlayback.Request,
                               href: String?, episodeHref: String?, count: Int?, download: Bool) {
        let sorted = streams.sorted { $0.title < $1.title }
        guard !sorted.isEmpty else { picker = nil; return }
        guard let first = selected ?? (sorted.count == 1 ? sorted.first : nil) else {
            choice = StreamChoice(play: PendingPlay(stream: sorted[0], streams: sorted, request: request,
                                                    href: href, episodeHref: episodeHref, count: count),
                                  download: download)
            picker = nil
            return
        }
        let play = PendingPlay(stream: first, streams: sorted, request: request, href: href,
                               episodeHref: episodeHref, count: count)
        if download {
            self.download(play)
        } else {
            pending = play
        }
        picker = nil
    }

    private func presentAfterPicker() {
        // A stream choice replaces the picker; its own dismissal plays.
        guard choice == nil else { return }
        presentPending()
    }

    private func presentPending() {
        guard let play = pending else { return }
        pending = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + streamSelectionDelay) {
            SimklPlayback.play(play.stream, streams: play.streams, request: play.request,
                               searchResultHref: play.href, episodeHref: play.episodeHref, availableCount: play.count)
        }
    }

    // MARK: - Loading and writing

    private func load() async {
        reloadEntry()
        if details == nil { details = SimklCatalogCache.shared.details(kind, simklID: simklID) }
        if kind.hasSimklEpisodes, episodes.isEmpty, let saved = SimklCatalogCache.shared.episodes(simklID: simklID) {
            episodes = saved
            pickSeason()
        }
        detailsFailed = false
        do {
            if let fresh = try await SimklCatalog.details(kind, simklID: simklID) { details = fresh }
        } catch {
            if details == nil { detailsFailed = true }
        }
        if kind.hasSimklEpisodes, let fresh = try? await SimklCatalog.loadEpisodes(simklID: simklID) {
            episodes = fresh
            pickSeason()
        }
    }

    /// Opens on the season of the episode the button plays.
    private func pickSeason() {
        guard season == nil else { return }
        season = SimklWatchTarget.episode(resume: resumeEpisode, watched: watched, episodes: episodes)?.season
            ?? SimklEpisodePlanner.regularSeasons(in: episodes).first
    }

    private func reloadEntry() {
        entry = service.titleCopy(kind).first { $0.id == simklID }
    }

    /// A second mark made while the first is still being sent starts from what that one saved;
    /// both started from the same copy, and the second put the first back.
    private func waitForLastSave() async {
        while busy { try? await Task.sleep(nanoseconds: 50_000_000) }
        reloadEntry()
    }

    private func mark(_ ref: SimklEpisodeRef, watched marking: Bool) async {
        await waitForLastSave()
        guard watched.contains(ref) != marking else { return }
        var newWatched = watched
        if marking { newWatched.insert(ref) } else { newWatched.remove(ref) }
        let mark = [SimklSeasonMark(number: ref.season, episodes: [ref.episode])]
        await save(status: SimklEpisodePlanner.statusAfterTick(current: entry?.status, marking: marking),
                   plan: SimklEpisodePlan(marks: marking ? mark : [], unmarks: marking ? [] : mark, watched: newWatched))
    }

    private func changeSeason(_ number: Int, marking: Bool) async {
        await waitForLastSave()
        let plan = SimklEpisodePlanner.seasonChange(number, marking: marking, watched: watched, episodes: episodes)
        guard !plan.marks.isEmpty || !plan.unmarks.isEmpty else { return }
        await save(status: SimklEpisodePlanner.statusAfterTick(current: entry?.status, marking: marking), plan: plan)
    }

    /// One write for this title through the durable queue; the page and the list's copy show it at once.
    private func save(status: MediaListStatus, plan: SimklEpisodePlan?) async {
        guard SimklAuthManager.shared.isLoggedIn else {
            message = String(localized: "library.sign_in_to_simkl_to_track")
            return
        }
        guard !SimklAuthManager.shared.needsReauthorization else {
            message = SimklError.readOnly.localizedDescription
            return
        }
        busy = true
        defer { busy = false }
        do {
            let delivered = try await service.saveTitle(
                simklID, kind: kind, status: status, score: entry?.score ?? 0, episodes: plan,
                ifAbsent: SimklTitleCopy.entry(simklID: simklID, kind: kind, title: title, posterURL: posterURL,
                                               year: details?.year, runtime: details?.runtime,
                                               totalEpisodes: details?.totalEpisodes, status: status))
            reloadEntry()
            if SimklAuthManager.shared.needsReauthorization {
                message = SimklError.readOnly.localizedDescription
            } else {
                message = delivered ? nil : String(localized: "library.simkl_couldnt_be_reached_this")
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
