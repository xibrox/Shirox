import SwiftUI

/// Detail page for a manga search result from a Luna-style manga module.
/// Mirrors DetailView's design language: parallax hero banner, poster +
/// module chip, material tag capsules, Synopsis, and an Episodes-style
/// chapter list. Reading is iOS-only; macOS renders the metadata and list
/// with a hint (same pattern as other iOS-only features).
struct MangaDetailView: View {
    let item: SearchItem
    /// Non-nil ⇒ offline mode: render these downloaded chapters from disk, skip
    /// the module/network load, and hide online-only controls.
    var offlineChapters: [MangaChapter]?
    /// Non-nil ⇒ AniList-first entry (from AniListMangaDetailView / relations):
    /// seed the metadata overlay directly instead of resolving a match.
    var aniListMedia: Media?
    /// The module this manga belongs to — a download's own source. Without it a downloaded
    /// manga showed (and saved reading progress under) whichever module happened to be
    /// active, so Continue Reading later reopened it in the wrong source.
    var moduleId: String?

    private var effectiveModuleId: String? { moduleId ?? ModuleManager.shared.activeModule?.id }
    private var effectiveModule: ModuleDefinition? {
        guard let id = effectiveModuleId else { return nil }
        return ModuleManager.shared.modules.first { $0.id == id }
    }

    /// Text chapters: read in the novel reader, and not downloaded (downloads are pages).
    private var isNovel: Bool { effectiveModule?.isNovel == true }

    @StateObject private var vm = MangaDetailViewModel()
    @ObservedObject private var progress = MangaProgressManager.shared
    @State private var isSynopsisExpanded = false
    @State private var newestFirst = false
    private var sortKey: String { "manga_\(effectiveModuleId ?? "unknown")_\(item.href)" }
    @State private var readerContext: ReaderContext?
    @State private var showMatchSheet = false
    /// The buttons the match and list-entry sheets grow out of.
    @Namespace private var sheetZoom
    @State private var leadingInset: CGFloat = 0
    @State private var selectedTab = 0
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    #if !os(tvOS)
    @ObservedObject private var mangaDownloads = MangaDownloadManager.shared
    @State private var isSelectionMode = false
    @State private var selectedChapterHrefs: Set<String> = []
    @State private var confirmDeleteAllDownloads = false
    @ObservedObject private var anilistAuth = AniListAuthManager.shared
    @ObservedObject private var malAuth = MALAuthManager.shared
    @State private var existingAniListEntry: LibraryEntry?
    @State private var existingMALEntry: LibraryEntry?
    @State private var showAniListEdit = false
    @State private var showMALEdit = false
    #endif

    private var platformBackground: Color {
        #if os(iOS)
        Color(UIColor.systemBackground)
        #elseif os(tvOS)
        Color.clear
        #else
        Color(NSColor.windowBackgroundColor)
        #endif
    }

    // Cross-platform bridges to the iOS-only selection/download state, so the
    // (non-guarded) chapter list compiles on macOS where that state is absent.
    private var chapterRowSelectionMode: Bool {
        #if !os(tvOS)
        return isSelectionMode
        #else
        return false
        #endif
    }

    private func selectedChapterHrefsContains(_ href: String) -> Bool {
        #if !os(tvOS)
        return selectedChapterHrefs.contains(href)
        #else
        return false
        #endif
    }

    private func mangaDownloadState(for chapter: MangaChapter) -> MangaDownloadState? {
        #if !os(tvOS)
        return mangaDownloads.item(forChapterHref: chapter.href)?.state
        #else
        return nil
        #endif
    }

    var body: some View {
        // Exhaustive branches: the fallback MUST be a real view. If no branch
        // rendered (initial state: not loading, no detail, no error), the
        // Group would resolve to nothing and the attached .task would never
        // fire — leaving the screen permanently blank.
        Group {
            if let detail = vm.detail {
                if usesFullScreen {
                    #if !os(tvOS)
                    fullScreenContent(detail)
                    #endif
                } else {
                    detailScrollView(detail)
                }
            } else if let error = vm.errorMessage {
                ContentUnavailableView(
                    isNovel ? LocalizedStringKey("shared.failed_to_load_chapters") : LocalizedStringKey("detail.couldnt_load_manga"),
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
                .fullScreenState()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("common.retry") { Task { await vm.load(item: item) } }
                    }
                }
            } else if usesFullScreen {
                #if !os(tvOS)
                FullScreenDetailSkeleton(title: item.title, imageURL: item.image)
                #endif
            } else {
                VStack(spacing: 12) {
                    ProgressView().scaleEffect(1.2)
                    Text("common.loading")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .observeSafeAreaLeading($leadingInset)
        #if os(iOS)
        // The new design's wide page does this itself, and needs to know the sidebar's width to.
        .ignoresSafeArea(edges: DetailLayoutSetting.usesCinematic(enabled: usesFullScreen, horizontalSizeClass: horizontalSizeClass) ? [] : [.top, .leading])
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundHidden()
        .scrollAwareNavTitle(vm.detail?.title ?? item.title)
        .modifier(DarkBars(isActive: usesFullScreen && (vm.detail != nil || vm.errorMessage == nil)))
        .appTint()
        .fullScreenCover(item: $readerContext) { ctx in
            ChapterReaderView(context: ctx)
        }
        #elseif os(macOS)
        .navigationTitle(vm.detail?.title ?? item.title)
        .modifier(DarkBars(isActive: usesFullScreen))
        // The reader opens in a window of its own.
        .onChangeOf(readerContext?.id) { _ in
            guard let ctx = readerContext else { return }
            MacReaderWindowManager.shared.open(ctx)
            readerContext = nil
        }
        #endif
        .toolbarZoomSource("match", in: sheetZoom) {
            if vm.detail != nil { matchToolbarButton }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Downloaded manga too: the site is still there to check for new chapters.
                if vm.detail != nil {
                    ModuleWebsiteButton(
                        href: item.href, moduleId: effectiveModuleId,
                        trackers: TrackerWebLinks.links(
                            anilist: vm.match?.aniListID ?? aniListMedia?.id,
                            mal: vm.match?.malID ?? vm.enrichment?.idMal ?? aniListMedia?.idMal,
                            simkl: nil, isManga: true))
                }
            }
        }
        .sheet(isPresented: $showMatchSheet) {
            AniListMatchingSearchView(
                initialTitle: vm.detail?.title ?? item.title,
                isLinked: vm.match != nil,
                onSelect: { picked in
                    if let picked {
                        let match = MangaMatch(
                            mangaHref: item.href, title: item.title,
                            aniListID: picked.id, malID: picked.idMal,
                            coverImage: picked.coverImage.best, totalChapters: picked.episodes,
                            confident: true)
                        MangaMatchManager.shared.saveMatch(match)
                        vm.match = match
                        vm.enrichment = nil
                        if let aid = match.aniListID {
                            Task { await vm.enrich(aniListID: aid) }
                        }
                    } else {
                        MangaMatchManager.shared.clearMatch(mangaHref: item.href)
                        vm.match = nil
                        vm.enrichment = aniListMedia
                    }
                },
                searchOverride: { keyword in
                    let results = try await AniListService.shared.searchManga(keyword: keyword, novels: isNovel)
                    return results.map { m in
                        Media(
                            id: m.id, idMal: m.idMal, provider: .anilist,
                            title: MediaTitle(romaji: m.title.romaji, english: m.title.english, native: m.title.native),
                            coverImage: MediaCoverImage(large: m.coverImage.large, extraLarge: m.coverImage.extraLarge),
                            bannerImage: nil, description: m.description, episodes: m.chapters,
                            status: nil, averageScore: m.averageScore, genres: m.genres,
                            season: nil, seasonYear: nil, nextAiringEpisode: nil, relations: nil,
                            type: "MANGA", format: nil)
                    }
                }
            )
            .zoomingOut(of: "match", in: sheetZoom, fromToolbar: true)
        }
        .onAppear { newestFirst = EpisodeSortManager.shared.isReversed(for: sortKey, unset: false) }
        .onChangeOf(newestFirst) { EpisodeSortManager.shared.setReversed($0, for: sortKey) }
        .task {
            if let aniListMedia {
                vm.enrichment = aniListMedia
            }
            if let offlineChapters {
                if vm.detail == nil {
                    vm.detail = MangaDetail(
                        title: item.title, image: item.image,
                        description: "", tags: [], chapters: offlineChapters)
                }
                // Tracking for downloads: a saved match works with no network, and when
                // online the AniList search and metadata fill in the rest. Both fail quietly
                // offline, leaving the downloaded chapters as they are.
                await vm.loadOfflineMatch(item: item)
                if vm.enrichment == nil, let aid = vm.match?.aniListID {
                    await vm.enrich(aniListID: aid)
                }
            } else {
                // Module calls go through whichever module is active, so a page opened for a
                // specific source has to make that source active before loading from it.
                if moduleId != nil, let module = effectiveModule, ModuleManager.shared.moduleReadyId != module.id {
                    _ = await ModuleManager.shared.selectAndAwaitReady(module)
                }
                await vm.load(item: item)
                if vm.enrichment == nil, let aid = vm.match?.aniListID {
                    await vm.enrich(aniListID: aid)
                }
            }
        }
        #if !os(tvOS)
        .task(id: [mangaAniListID, mangaMALID].map { $0.map(String.init) ?? "-" }.joined()) {
            if anilistAuth.isLoggedIn, let aid = mangaAniListID {
                if let raw = try? await AniListLibraryService.shared.fetchEntry(mediaId: aid, type: .manga) {
                    existingAniListEntry = AniListProvider.shared.mapEntry(raw)
                }
            }
            if malAuth.isLoggedIn, let mid = mangaMALID, let detail = vm.detail,
               let entry = try? await MALMangaLibraryService.shared.fetchEntry(malId: mid) {
                existingMALEntry = MALMangaLibraryService.libraryEntry(
                    from: entry, media: editorMedia(provider: .mal, id: mid, detail: detail))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AniListEntryExtrasChange.notification)) { note in
            guard let change = note.object as? AniListEntryExtrasChange else { return }
            existingAniListEntry = change.apply(to: existingAniListEntry)
        }
        .adaptiveSheet(isPresented: $showAniListEdit) {
            if let aid = mangaAniListID, let detail = vm.detail {
                LibraryEntryEditSheet(
                    entry: existingAniListEntry,
                    media: editorMedia(provider: .anilist, id: aid, detail: detail),
                    progressUnit: "chapter",
                    onSave: { status, progress, score in
                        Task {
                            try? await AniListLibraryService.shared.updateEntry(
                                mediaId: aid, status: status, progress: progress, score: score, type: .manga)
                            if let raw = try? await AniListLibraryService.shared.fetchEntry(mediaId: aid, type: .manga) {
                                existingAniListEntry = AniListProvider.shared.mapEntry(raw)
                            }
                        }
                    },
                    onDelete: existingAniListEntry != nil ? {
                        if let entryId = existingAniListEntry?.id {
                            existingAniListEntry = nil
                            Task { try? await AniListLibraryService.shared.deleteEntry(entryId: entryId) }
                        }
                    } : nil)
                .adaptivePresentationDetents([.medium, .large])
                .zoomingOut(of: "anilistEdit", in: sheetZoom)
            }
        }
        .adaptiveSheet(isPresented: $showMALEdit) {
            if let mid = mangaMALID, let detail = vm.detail {
                LibraryEntryEditSheet(
                    entry: existingMALEntry,
                    media: editorMedia(provider: .mal, id: mid, detail: detail),
                    progressUnit: "chapter",
                    onSave: { status, progress, score in
                        Task {
                            try? await MALMangaLibraryService.shared.updateEntry(
                                malId: mid, status: status, progress: progress, score: score)
                            if let entry = try? await MALMangaLibraryService.shared.fetchEntry(malId: mid) {
                                existingMALEntry = MALMangaLibraryService.libraryEntry(
                                    from: entry, media: editorMedia(provider: .mal, id: mid, detail: detail))
                            }
                        }
                    },
                    onDelete: existingMALEntry != nil ? {
                        existingMALEntry = nil
                        Task { try? await MALMangaLibraryService.shared.deleteEntry(malId: mid) }
                    } : nil)
                .adaptivePresentationDetents([.medium, .large])
                .zoomingOut(of: "malEdit", in: sheetZoom)
            }
        }
        #endif
    }

    // MARK: - Tracking match

    /// Top-right control mirroring DetailView's AniList link button. Opens the
    /// shared `AniListMatchingSearchView` (posters + unlink), pointed at manga.
    @ViewBuilder private var matchToolbarButton: some View {
        Button { showMatchSheet = true } label: {
            IconView(vm.match != nil ? "link.circle.fill" : "link.badge.plus")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
        }
    }

    // MARK: - Layout

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }

    #if !os(tvOS)
    /// The new design's page: artwork, title and Read on the first screen, then the chapters, related
    /// manga and details as tabs.
    private func fullScreenContent(_ detail: MangaDetail) -> some View {
        let synopsis = detail.description.isEmpty ? (vm.enrichment?.plainDescription ?? "") : detail.description
        let relations = (vm.enrichment?.relations?.edges ?? []).filter { $0.node.isManga }
        var tabs = [(id: 0, title: String(localized: "detail.chapters_menu"))]
        if !relations.isEmpty { tabs.append((id: 1, title: String(localized: "detail.relations"))) }
        tabs.append((id: 2, title: String(localized: "library.details")))
        let showDetails = { withAnimation(.easeInOut(duration: 0.22)) { selectedTab = 2 } }
        return FullScreenDetail(
            title: detail.title,
            facts: [effectiveModule?.sourceName, vm.enrichment?.averageScore.map { "\($0)%" }, vm.enrichment?.statusDisplay]
                .compactMap { $0 },
            synopsis: synopsis,
            imageURL: detail.image,
            space: "mangaDetailScroll",
            onMore: showDetails
        ) {
            VStack(spacing: 12) {
                readButton(detail)
                libraryControls(detail)
            }
        } content: {
            FullScreenTabs(tabs: tabs, selection: $selectedTab) { EmptyView() }
            Group {
                switch selectedTab {
                case 0: chaptersSection(detail)
                case 1: mangaRelationsSection(relations)
                default:
                    VStack(alignment: .leading, spacing: 24) {
                        FullScreenGenres(genres: vm.enrichment?.genres ?? detail.tags)
                        MediaDetailsContent(aniListID: mangaAniListID, synopsis: synopsis)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.horizontal, FullScreenMetrics.margin - 16)
        }
    }
    #endif

    private func detailScrollView(_ detail: MangaDetail) -> some View {
        let displayTags = vm.enrichment?.genres ?? detail.tags
        let synopsis = detail.description.isEmpty
            ? (vm.enrichment?.plainDescription ?? "")
            : detail.description
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                heroSection(detail)
                VStack(alignment: .leading, spacing: 0) {
                    if !displayTags.isEmpty {
                        tagsSection(displayTags).padding(.top, 12)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        if !synopsis.isEmpty {
                            synopsisSection(text: synopsis).padding(.top, 16)
                        }
                        #if os(iOS)
                        readButton(detail)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                            .padding(.top, synopsis.isEmpty ? 16 : 0)
                        libraryControls(detail)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                        #elseif os(macOS)
                        VStack(alignment: .leading, spacing: 0) {
                            readButton(detail)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                                .padding(.top, synopsis.isEmpty ? 16 : 0)
                            libraryControls(detail)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                        }
                        .frame(maxWidth: 520, alignment: .leading)
                        #endif
                    }
                    if let edges = vm.enrichment?.relations?.edges {
                        let mangaRelations = edges.filter { $0.node.isManga }
                        if !mangaRelations.isEmpty {
                            mangaRelationsSection(mangaRelations).padding(.top, 16)
                        }
                    }
                    chaptersSection(detail)
                }
                .padding(.leading, leadingInset)
            }
            .padding(.bottom, 30)
        }
        .softScrollEdges([.bottom, .leading, .trailing])
        .hideScrollEdgeEffect(.top)
        .coordinateSpace(name: "mangaDetailScroll")
        .ignoresSafeArea(edges: [.top, .leading])
    }

    // MARK: - Hero (mirrors DetailView's parallax banner)

    private func heroSection(_ detail: MangaDetail) -> some View {
        #if os(iOS)
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        #else
        let isIPad = false
        #endif
        let baseHeight: CGFloat = isIPad ? 500 : 420

        return ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                let scrollY = proxy.frame(in: .named("mangaDetailScroll")).minY
                // Stretch from the first point of the pull, by the whole distance: the content
                // moves down by `scrollY`, so anything less leaves a gap above the artwork.
                let isPullingDown = scrollY > 0
                let stretchAmount = isPullingDown ? scrollY : 0
                let scale = isPullingDown ? (1.0 + (stretchAmount / max(baseHeight, 1))) : 1.0

                CachedAsyncImage(urlString: detail.image)
                    .frame(width: proxy.size.width, height: baseHeight)
                    .clipped()
                    .scaleEffect(isPullingDown ? scale : 1.0, anchor: .bottom)
            }
            .frame(height: baseHeight)

            CurvedGradientShadow(height: 350, color: platformBackground, style: .subtle)

            HStack(alignment: .bottom, spacing: 14) {
                CachedAsyncImage(urlString: detail.image)
                    .frame(width: 110, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .glassChrome(RoundedRectangle(cornerRadius: 12), enabled: true, off: Color.clear)
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                    .expandablePoster {
                        CachedAsyncImage(urlString: detail.image, contentMode: .fit)
                    }

                VStack(alignment: .leading, spacing: 8) {
                    Text(detail.title)
                        .font(.title3.weight(.bold))
                        .lineLimit(3)
                        .heroTitleAnchor(in: "mangaDetailScroll")
                        .copyTitleContextMenu(detail.title)

                    if let module = effectiveModule {
                        HStack(spacing: 5) {
                            CachedAsyncImage(urlString: module.iconUrl ?? "", base64String: module.iconData)
                                .frame(width: 14, height: 14)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                            Text(module.sourceName)
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.1), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                    }

                    if let enrich = vm.enrichment {
                        HStack(spacing: 6) {
                            if let score = enrich.averageScore {
                                Label("\(score)%", icon: "star.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.1), in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                            }
                            if let status = enrich.statusDisplay {
                                Text(status)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.1), in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                            }
                        }
                    }

                    Text("detail.chapters \(detail.chapters.count)")
                        .font(.caption2).fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.1), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.leading, leadingInset)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Tags (DetailView's metadataTag style)

    private func tagsSection(_ tags: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary.opacity(0.8))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 4)
    }

    // MARK: - Synopsis

    private func synopsisSection(text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("detail.synopsis")
                .font(.title3.weight(.bold))
                .padding(.horizontal, 16)

            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(isSynopsisExpanded ? nil : 4)
                .padding(.horizontal, 16)
                .onTapGesture {
                    withAnimation(.spring()) {
                        isSynopsisExpanded.toggle()
                    }
                }
                .copyDescriptionContextMenu(text)
        }
    }

    // MARK: - Relations (AniList overlay)

    private func mangaRelationsSection(_ edges: [MediaRelationEdge]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("detail.relations").font(.title3.weight(.bold)).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(edges) { edge in
                        CardLink {
                            AniListMangaDetailView(mediaId: edge.node.id, preloadedMedia: edge.node)
                        } card: {
                            MangaRelationCard(edge: edge)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Read button (DetailView's watchButton style)

    #if !os(tvOS)
    private func readButton(_ detail: MangaDetail) -> some View {
        let hasProgress = progress.lastRead(for: item.href) != nil
        return Button {
            openContinue(readableDetail(detail))
        } label: {
            HStack(spacing: 10) {
                IconView("book.fill")
                    .font(.system(size: 13, weight: .bold))
                Text(hasProgress ? String(localized: "shared.continue_reading") : String(localized: "detail.start_reading"))
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .watchCapsule()
        }
        .pressable()
        .disabled(liveChapters(for: detail).isEmpty)
    }
    #endif

    #if !os(tvOS)
    // MARK: - Reading-list editor (mirrors DetailView's per-service controls)

    private var mangaAniListID: Int? { vm.enrichment?.isManga == true ? vm.enrichment?.id : vm.match?.aniListID }
    private var mangaMALID: Int? { vm.enrichment?.idMal ?? vm.match?.malID }

    private func editorMedia(provider: ProviderType, id: Int, detail: MangaDetail) -> Media {
        if let e = vm.enrichment { return e }
        return Media(
            id: id, idMal: mangaMALID, provider: provider,
            title: MediaTitle(romaji: detail.title, english: detail.title, native: nil),
            coverImage: MediaCoverImage(large: detail.image, extraLarge: detail.image),
            bannerImage: nil, description: detail.description,
            episodes: vm.match?.totalChapters, status: nil, averageScore: nil, genres: nil,
            season: nil, seasonYear: nil, nextAiringEpisode: nil, relations: nil,
            type: "MANGA", format: nil)
    }

    @ViewBuilder private func libraryControls(_ detail: MangaDetail) -> some View {
        HStack(spacing: 10) {
            if anilistAuth.isLoggedIn, mangaAniListID != nil {
                listButton(
                    title: existingAniListEntry.map { "\($0.status.displayName(for: .manga)) \($0.progress)/\(vm.match?.totalChapters.map(String.init) ?? "?")" } ?? String(localized: "detail.add_to_anilist"),
                    systemImage: "list.bullet.rectangle", zoomID: "anilistEdit") { showAniListEdit = true }
            }
            if malAuth.isLoggedIn, mangaMALID != nil {
                listButton(
                    title: existingMALEntry.map { String(localized: "detail.mal_status_progress \($0.status.displayName(for: .manga)) \($0.progress)") } ?? String(localized: "detail.add_to_mal"),
                    systemImage: "list.bullet.rectangle", zoomID: "malEdit") { showMALEdit = true }
            }
        }
    }

    /// `zoomID` names the sheet that grows out of it.
    private func listButton(title: String, systemImage: String, zoomID: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                IconView(systemImage).font(.system(size: 13, weight: .bold))
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
            .foregroundStyle(.primary)
        }
        .pressable()
        .zoomSource(zoomID, in: sheetZoom, cornerRadius: 22)
    }
    #endif

    // MARK: - Chapters (mirrors episodesSection header)

    /// Offline mode reads the downloaded chapters live from the manager (so a
    /// delete updates in place and an emptied manga collapses); online uses the
    /// module's list.
    private func liveChapters(for detail: MangaDetail) -> [MangaChapter] {
        #if !os(tvOS)
        if offlineChapters != nil {
            return mangaDownloads.downloadedChapters(forMangaHref: item.href)
        }
        #endif
        return detail.chapters
    }

    #if !os(tvOS)
    private var downloadedItemsForThisManga: [MangaDownloadItem] {
        mangaDownloads.items.filter { $0.mangaHref == item.href }
    }
    #endif

    private func chaptersSection(_ detail: MangaDetail) -> some View {
        let visibleChapters = liveChapters(for: detail)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                HStack(spacing: 8) {
                    // On the full-screen page the tab says it.
                    if !usesFullScreen {
                        Text("detail.chapters_menu")
                            .font(.title3.weight(.bold))
                    }
                    Text("\(visibleChapters.count)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(platformBackground)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.primary, in: Capsule())
                }
                Spacer()

                HStack(spacing: 8) {
                    #if !os(tvOS)
                    // A visible way to delete what's downloaded. It was only behind a swipe or
                    // a long press on the Downloads tab, or select mode here, and people
                    // reported there was no way at all.
                    if offlineChapters != nil, !downloadedItemsForThisManga.isEmpty {
                        Button(role: .destructive) { confirmDeleteAllDownloads = true } label: {
                            IconView("trash")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.red)
                                .frame(width: 36, height: 36)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                        }
                        .pressable()
                        .accessibilityLabel("detail.delete_downloaded_chapters")
                        .confirmationDialog("detail.delete_all_downloaded_chapters \(downloadedItemsForThisManga.count)",
                                            isPresented: $confirmDeleteAllDownloads, titleVisibility: .visible) {
                            Button("detail.delete_downloads", role: .destructive) {
                                mangaDownloads.removeAll(downloadedItemsForThisManga)
                            }
                        }
                    }
                    // Selecting is for downloading and deleting downloads.
                    if !isNovel {
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                isSelectionMode.toggle()
                                if !isSelectionMode { selectedChapterHrefs.removeAll() }
                            }
                        } label: {
                            IconView(isSelectionMode ? "checkmark.circle.fill" : "checkmark.circle")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(isSelectionMode ? platformBackground : .primary)
                                .frame(width: 36, height: 36)
                                .background(isSelectionMode ? Color.primary : Color.clear, in: Circle())
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                        }
                        .pressable()
                    }
                    #endif

                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            newestFirst.toggle()
                        }
                    } label: {
                        IconView("arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .rotationEffect(.degrees(newestFirst ? 180 : 0))
                            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: newestFirst)
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    }
                    .pressable()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            #if !os(tvOS)
            if isSelectionMode {
                let completedHrefs = Set(mangaDownloads.items.filter { $0.state == .completed }.map { $0.chapterHref })
                let toDownload = MangaDownloadPlanning.pendingDownloadCount(
                    selectedHrefs: selectedChapterHrefs, completedHrefs: completedHrefs)
                let toDelete = selectedChapterHrefs.intersection(completedHrefs).count
                HStack {
                    Button(selectedChapterHrefs.count == visibleChapters.count ? String(localized: "detail.deselect_all") : String(localized: "detail.select_all")) {
                        if selectedChapterHrefs.count == visibleChapters.count {
                            selectedChapterHrefs.removeAll()
                        } else {
                            selectedChapterHrefs = Set(visibleChapters.map { $0.href })
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.1), in: Capsule())

                    Spacer()

                    if toDelete > 0 {
                        Button(role: .destructive) {
                            for href in selectedChapterHrefs {
                                if let it = mangaDownloads.item(forChapterHref: href), it.state == .completed {
                                    mangaDownloads.remove(it)
                                }
                            }
                            selectedChapterHrefs.removeAll()
                        } label: {
                            Label("detail.delete \(toDelete)", icon: "trash.fill").font(.subheadline.weight(.bold))
                        }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.small).clipShape(Capsule())
                    }
                    if toDownload > 0 && offlineChapters == nil {
                        Button {
                            let chapters = visibleChapters.filter {
                                selectedChapterHrefs.contains($0.href) && !completedHrefs.contains($0.href)
                            }
                            mangaDownloads.batchDownload(chapters: chapters, context: downloadContext(detail))
                            selectedChapterHrefs.removeAll()
                            isSelectionMode = false
                        } label: {
                            Label("detail.download \(toDownload)", icon: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.bold)).foregroundStyle(platformBackground)
                        }
                        .buttonStyle(.borderedProminent).appTint().controlSize(.small).clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4)
            }
            #endif

            if visibleChapters.isEmpty {
                Text(offlineChapters == nil ? String(localized: "common.no_chapters_found") : String(localized: "detail.no_downloaded_chapters"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                let ordered = newestFirst ? Array(visibleChapters.reversed()) : visibleChapters
                let lastRead = progress.lastRead(for: item.href)
                LazyVStack(spacing: 8) {
                    ForEach(ordered) { chapter in
                        MangaChapterRowView(
                            chapter: chapter,
                            isRead: progress.isChapterRead(mangaHref: item.href, chapterHref: chapter.href),
                            progress: lastRead?.chapterHref == chapter.href
                                ? MangaProgressManager.progressFraction(
                                    pageIndex: lastRead?.pageIndex ?? 0,
                                    totalPages: lastRead?.totalPages ?? 0)
                                : nil,
                            onTap: {
                                #if !os(tvOS)
                                if isSelectionMode {
                                    if selectedChapterHrefs.contains(chapter.href) {
                                        selectedChapterHrefs.remove(chapter.href)
                                    } else {
                                        selectedChapterHrefs.insert(chapter.href)
                                    }
                                } else {
                                    openChapter(chapter, detail: readableDetail(detail))
                                }
                                #endif
                            },
                            onMarkRead: {
                                MangaProgressManager.shared.markChapterRead(
                                    mangaHref: item.href, chapterHref: chapter.href)
                            },
                            onMarkUnread: {
                                MangaProgressManager.shared.markChapterUnread(
                                    mangaHref: item.href, chapterHref: chapter.href)
                            },
                            isSelectionMode: chapterRowSelectionMode,
                            isSelected: selectedChapterHrefsContains(chapter.href),
                            downloadState: mangaDownloadState(for: chapter),
                            onDownload: offlineChapters == nil && !isNovel ? {
                                #if !os(tvOS)
                                mangaDownloads.download(chapter: chapter, context: downloadContext(detail))
                                #endif
                            } : nil,
                            onDeleteDownload: {
                                #if !os(tvOS)
                                if let it = mangaDownloads.item(forChapterHref: chapter.href) { mangaDownloads.remove(it) }
                                #endif
                            }
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Reader launching

    #if !os(tvOS)
    /// The detail the reader opens on. Offline, that is the chapters still on disk — the list
    /// captured on entry goes stale as chapters are deleted, and the reader would then try to
    /// fetch a removed chapter from the network.
    private func readableDetail(_ detail: MangaDetail) -> MangaDetail {
        guard offlineChapters != nil else { return detail }
        return MangaDetail(title: detail.title, image: detail.image, description: detail.description,
                           tags: detail.tags, chapters: liveChapters(for: detail))
    }

    private func openChapter(_ chapter: MangaChapter, detail: MangaDetail) {
        guard let idx = detail.chapters.firstIndex(where: { $0.href == chapter.href }) else { return }
        let last = progress.lastRead(for: item.href)
        let isResume = last?.chapterHref == chapter.href
        readerContext = makeContext(
            detail: detail, chapterIndex: idx,
            resumePage: isResume ? last?.pageIndex : nil,
            resumeFraction: isResume ? last?.pageFraction : nil)
    }

    private func openContinue(_ detail: MangaDetail) {
        // Opening the reader with no chapters leaves it with nothing to display; the reader
        // handles this as an error state, but there is no point pushing it in the first place.
        guard !detail.chapters.isEmpty else {
            ToastManager.shared.show(message: String(localized: "common.no_chapters_found"), type: .error)
            return
        }
        if let last = progress.lastRead(for: item.href),
           let idx = detail.chapters.firstIndex(where: { $0.href == last.chapterHref }) {
            readerContext = makeContext(
                detail: detail, chapterIndex: idx,
                resumePage: last.pageIndex, resumeFraction: last.pageFraction)
        } else {
            readerContext = makeContext(detail: detail, chapterIndex: 0, resumePage: nil, resumeFraction: nil)
        }
    }

    private func downloadContext(_ detail: MangaDetail) -> MangaDownloadContext {
        MangaDownloadContext(
            mangaTitle: detail.title,
            mangaHref: item.href,
            coverImage: detail.image,
            moduleId: effectiveModuleId ?? "")
    }

    private func makeContext(detail: MangaDetail, chapterIndex: Int,
                             resumePage: Int?, resumeFraction: Double?) -> ReaderContext {
        ReaderContext(
            mangaTitle: detail.title,
            mangaHref: item.href,
            coverImage: detail.image,
            moduleId: effectiveModuleId ?? "",
            chapters: detail.chapters,
            chapterIndex: chapterIndex,
            resumePage: resumePage,
            resumeFraction: resumeFraction,
            match: vm.match
        )
    }
    #endif
}

// MARK: - Relation card (lightweight; RelationCard is anime/TVDB-only)

private struct MangaRelationCard: View {
    let edge: MediaRelationEdge

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedAsyncImage(urlString: edge.node.coverImage.thumb ?? "")
                .frame(width: 110, height: 165)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    Text(edge.formattedRelation)
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(Color.black.opacity(0.4), in: Capsule())
                        .padding(8)
                }
            CardTitle(edge.node.title.displayTitle)
                .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(width: 110, alignment: .leading)
        }
        .fullTitleContextMenu(edge.node.title.displayTitle)
    }
}

// MARK: - Chapter row (mirrors EpisodeRowView's card design)

private struct MangaChapterRowView: View {
    let chapter: MangaChapter
    let isRead: Bool
    var progress: Double?
    let onTap: () -> Void
    var onMarkRead: (() -> Void)?
    var onMarkUnread: (() -> Void)?
    var isSelectionMode: Bool = false
    var isSelected: Bool = false
    var downloadState: MangaDownloadState?
    var onDownload: (() -> Void)?
    var onDeleteDownload: (() -> Void)?

    private var showsProgressBar: Bool {
        if let progress, progress > 0, !isRead { return true }
        return false
    }

    // Adaptive background color that works in both light and dark mode
    private var adaptiveBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #elseif os(tvOS)
        Color.clear
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(isRead ? Color.green : Color.primary)
                            .frame(width: 40, height: 40)
                        if isRead {
                            IconView("checkmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)   // green is dark enough in both modes
                        } else {
                            // One line, shrunk to fit: with only a scale factor, a larger text size
                            // wrapped "200" into "20 / 0" inside the circle.
                            Text(chapter.displayNumber)
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(adaptiveBackground)
                                .lineLimit(1)
                                .minimumScaleFactor(0.4)
                                .frame(width: 34)
                        }
                    }
                    .shadow(color: (isRead ? Color.green : Color.primary).opacity(0.3),
                            radius: 4, y: 2)

                    Text(chapter.displayName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Spacer()

                    if let progress, progress > 0, !isRead {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    if isSelectionMode {
                        IconView(isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    } else if let downloadState {
                        switch downloadState {
                        case .completed:
                            Menu {
                                Button(role: .destructive) { onDeleteDownload?() } label: {
                                    Label("detail.delete_download", icon: "trash")
                                }
                            } label: {
                                IconView("checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(.green)
                                    .padding(8).background(Color.primary.opacity(0.1), in: Circle())
                            }
                        case .downloading, .pending:
                            ProgressView().controlSize(.small)
                        case .failed:
                            Button { onDownload?() } label: {
                                IconView("exclamationmark.arrow.circlepath")
                                    .font(.caption).foregroundStyle(.orange)
                                    .padding(8).background(Color.primary.opacity(0.1), in: Circle())
                            }
                            .pressable()
                        }
                    } else if let onDownload {
                        Button(action: onDownload) {
                            IconView("arrow.down.circle")
                                .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                                .padding(8).background(Color.primary.opacity(0.1), in: Circle())
                        }
                        .pressable()
                    }

                    IconView("book.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(8)
                        .background(Color.primary.opacity(0.1), in: Circle())
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, showsProgressBar ? 6 : 12)

                if let p = progress, showsProgressBar {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.15))
                            Capsule()
                                .fill(Color.primary)
                                .frame(width: geo.size.width * p)
                        }
                        .frame(height: 3)
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
            }
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .contextMenu {
            if isRead {
                Button { onMarkUnread?() } label: {
                    Label("detail.mark_as_unread", icon: "xmark.circle")
                }
            } else {
                Button { onMarkRead?() } label: {
                    Label("detail.mark_as_read", icon: "checkmark.circle")
                }
            }
            // Mirrors the episode row's menu. A chapter could only be downloaded one at a
            // time through the small row button or by entering select mode, while the
            // equivalent for anime was right there on long-press.
            if let onDownload {
                Divider()
                Button { onDownload() } label: {
                    Label("detail.download_chapter", icon: "arrow.down.circle")
                }
                .disabled(downloadState == .completed || downloadState == .downloading || downloadState == .pending)
            }
            if let onDeleteDownload, downloadState == .completed {
                Divider()
                Button(role: .destructive) { onDeleteDownload() } label: {
                    Label("detail.delete_download", icon: "trash")
                }
            }
        }
    }
}
