import Combine

#if !os(tvOS)
import SwiftUI

struct DownloadsView: View {
    @ObservedObject private var dm = DownloadManager.shared
    @ObservedObject private var mdm = MangaDownloadManager.shared
    @ObservedObject private var continueWatching = ContinueWatchingManager.shared
    @ObservedObject private var mangaProgress = MangaProgressManager.shared
    @EnvironmentObject private var moduleManager: ModuleManager

    // MARK: - Filtering & sorting

    private enum KindFilter: String, CaseIterable, Identifiable {
        case all = "All", anime = "Anime", manga = "Manga"
        var id: Self { self }

        var showsAnime: Bool { self != .manga }
        var showsManga: Bool { self != .anime }

        var title: String {
            switch self {
            case .all:   return String(localized: "common.all")
            case .anime: return String(localized: "common.anime")
            case .manga: return String(localized: "common.manga")
            }
        }
    }

    fileprivate enum SortOrder: String, CaseIterable, Identifiable {
        case title = "Title"
        case recent = "Recently Downloaded"
        var id: Self { self }

        /// The raw value is what's stored; this is what the menu shows.
        var title: String {
            switch self {
            case .title:  return String(localized: "common.title")
            case .recent: return String(localized: "downloads.recently_downloaded")
            }
        }
    }

    @State private var kindFilter: KindFilter = .all
    @AppStorage("downloadsSortOrder") private var sortOrder: SortOrder = .title
    @State private var searchText = ""
    @State private var storage: StorageUsage?
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @AppStorage(DetailLayoutSetting.fullScreenWideKey) private var fullScreenWide = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isSearchingWall = false
    /// The kinds whose wall is scrolled down from its top.
    @State private var scrolledWalls: Set<KindFilter> = []

    private var showsAnime: Bool { kindFilter.showsAnime }
    private var showsManga: Bool { kindFilter.showsManga }

    private func matchesSearch(_ title: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || title.localizedCaseInsensitiveContains(query)
    }

    // MARK: - Grouping

    private struct MediaGroup: Identifiable {
        let id: String
        let mediaTitle: String
        let imageUrl: String
        let items: [DownloadItem]
        let lastDownloaded: Date
    }

    private struct ModuleGroup: Identifiable {
        let id: String
        let moduleName: String
        let iconUrl: String?
        let iconData: String?
        let mediaGroups: [MediaGroup]
    }

    /// A whole downloaded title queued for deletion, pending confirmation. Deleting every
    /// episode or chapter of a show is not something to do on an accidental swipe.
    private struct PendingGroupDelete: Identifiable {
        let id = UUID()
        let title: String
        let count: Int
        let unit: String
        let delete: () -> Void
    }

    /// One bulk action in a section header.
    private struct SectionAction: Identifiable {
        let id = UUID()
        let title: String
        var systemImage: String?
        var isDestructive = false
        let run: () -> Void

        init(title: String, systemImage: String? = nil, isDestructive: Bool = false, run: @escaping () -> Void) {
            self.title = title
            self.systemImage = systemImage
            self.isDestructive = isDestructive
            self.run = run
        }
    }

    /// A section header with trailing bulk actions. A dead provider can fail twenty episodes
    /// at once, and clearing those one swipe at a time was the single most-reported annoyance
    /// in this tab — these act on the whole section. More than two actions fold into a menu so
    /// the header doesn't wrap.
    @ViewBuilder
    private func sectionHeader(_ title: String, detail: String? = nil, actions: [SectionAction]) -> some View {
        HStack {
            Text(title)
            if let detail {
                Text(detail)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if actions.count > 2 {
                Menu {
                    ForEach(actions) { action in
                        Button(role: action.isDestructive ? .destructive : nil, action: action.run) {
                            Label(action.title, icon: action.systemImage ?? "circle")
                        }
                    }
                } label: {
                    IconView("ellipsis.circle")
                        .font(.body)
                }
                .textCase(nil)
            } else {
                ForEach(actions) { action in
                    Button(action.title, role: action.isDestructive ? .destructive : nil, action: action.run)
                        .font(.caption.weight(.semibold))
                        .textCase(nil)
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    @State private var pendingGroupDelete: PendingGroupDelete?

    private var inProgress: [DownloadItem] {
        // `.paused` belongs here: it's a download the user still wants, just stopped. Left out,
        // pausing one made it vanish from the tab with no way to resume it.
        dm.items.filter { $0.state == .downloading || $0.state == .pending || $0.state == .paused }
            .filter { matchesSearch($0.mediaTitle) }
            .sorted { ($0.mediaTitle, $0.episodeNumber) < ($1.mediaTitle, $1.episodeNumber) }
    }

    private var failed: [DownloadItem] {
        dm.items.filter { $0.state == .failed && matchesSearch($0.mediaTitle) }
            .sorted { ($0.mediaTitle, $0.episodeNumber) < ($1.mediaTitle, $1.episodeNumber) }
    }

    private func sortGroups<T>(_ groups: [T], title: (T) -> String, date: (T) -> Date) -> [T] {
        switch sortOrder {
        case .title:
            return groups.sorted { title($0).localizedCaseInsensitiveCompare(title($1)) == .orderedAscending }
        case .recent:
            return groups.sorted { date($0) > date($1) }
        }
    }

    private var moduleGroups: [ModuleGroup] {
        let completed = dm.items.filter { $0.state == .completed && matchesSearch($0.mediaTitle) }
        let byModule = Dictionary(grouping: completed) { $0.moduleId ?? "" }

        let groups = byModule.map { moduleId, items in
            let module = moduleManager.modules.first { $0.id == moduleId }
            let moduleName = module?.sourceName ?? (moduleId.isEmpty ? String(localized: "downloads.unknown_source") : moduleId)

            let byMedia = Dictionary(grouping: items) { $0.mediaTitle }
            let mediaGroups = byMedia.map { title, eps in
                MediaGroup(
                    id: title,
                    mediaTitle: title,
                    imageUrl: eps.first?.imageUrl ?? "",
                    items: eps.sorted { $0.episodeNumber < $1.episodeNumber },
                    lastDownloaded: eps.map { $0.completedAt ?? $0.createdAt }.max() ?? .distantPast
                )
            }

            return ModuleGroup(
                id: moduleId,
                moduleName: moduleName,
                iconUrl: module?.iconUrl,
                iconData: module?.iconData,
                mediaGroups: sortGroups(mediaGroups, title: \.mediaTitle, date: \.lastDownloaded)
            )
        }
        return sortGroups(groups, title: \.moduleName,
                          date: { $0.mediaGroups.map(\.lastDownloaded).max() ?? .distantPast })
    }

    // MARK: - Manga grouping

    private struct MangaGroup: Identifiable {
        let id: String            // mangaHref
        let mangaTitle: String
        let coverImage: String
        let moduleId: String
        let items: [MangaDownloadItem]
        let lastDownloaded: Date
    }

    private struct MangaModuleGroup: Identifiable {
        let id: String
        let moduleName: String
        let iconUrl: String?
        let iconData: String?
        let mangaGroups: [MangaGroup]
    }

    private var mangaInProgress: [MangaDownloadItem] {
        mdm.items.filter { ($0.state == .downloading || $0.state == .pending) && matchesSearch($0.mangaTitle) }
            .sorted { ($0.mangaTitle, $0.chapterNumber) < ($1.mangaTitle, $1.chapterNumber) }
    }
    private var mangaFailed: [MangaDownloadItem] {
        mdm.items.filter { $0.state == .failed && matchesSearch($0.mangaTitle) }
            .sorted { ($0.mangaTitle, $0.chapterNumber) < ($1.mangaTitle, $1.chapterNumber) }
    }

    private var mangaModuleGroups: [MangaModuleGroup] {
        let completed = mdm.items.filter { $0.state == .completed && matchesSearch($0.mangaTitle) }
        let groups = Dictionary(grouping: completed) { $0.moduleId }.map { moduleId, items in
            let module = moduleManager.modules.first { $0.id == moduleId }
            let byManga = Dictionary(grouping: items) { $0.mangaHref }
            let groups = byManga.map { href, chs in
                MangaGroup(
                    id: href, mangaTitle: chs.first?.mangaTitle ?? href,
                    coverImage: chs.first?.coverImage ?? "", moduleId: moduleId,
                    items: chs.sorted { $0.chapterNumber < $1.chapterNumber },
                    lastDownloaded: chs.map { $0.completedAt ?? $0.createdAt }.max() ?? .distantPast)
            }
            return MangaModuleGroup(
                id: moduleId,
                moduleName: module?.sourceName ?? (moduleId.isEmpty ? String(localized: "downloads.unknown_source") : moduleId),
                iconUrl: module?.iconUrl, iconData: module?.iconData,
                mangaGroups: sortGroups(groups, title: \.mangaTitle, date: \.lastDownloaded))
        }
        return sortGroups(groups, title: \.moduleName,
                          date: { $0.mangaGroups.map(\.lastDownloaded).max() ?? .distantPast })
    }

    // MARK: - Bulk actions

    /// Pauses by id, re-reading each item first: pausing one re-runs the queue, which can
    /// start a download that was still `.pending` in the list captured beforehand.
    private func pauseAll(_ items: [DownloadItem]) {
        let ordered = items.filter { $0.state == .pending } + items.filter { $0.state == .downloading }
        for id in ordered.map(\.id) {
            if let fresh = dm.items.first(where: { $0.id == id }) { dm.pause(fresh) }
        }
    }

    private func downloadingActions(active: [DownloadItem], paused: [DownloadItem]) -> [SectionAction] {
        var actions: [SectionAction] = []
        if !active.isEmpty {
            actions.append(SectionAction(title: String(localized: "downloads.pause_all"), systemImage: "pause.fill") { pauseAll(active) })
        }
        if !paused.isEmpty {
            actions.append(SectionAction(title: String(localized: "downloads.resume_all"), systemImage: "play.fill") { resumeAll(paused) })
        }
        actions.append(SectionAction(title: String(localized: "downloads.cancel_all"), systemImage: "xmark", isDestructive: true) {
            dm.removeAll(inProgress)
        })
        return actions
    }

    private func resumeAll(_ items: [DownloadItem]) {
        for item in items where item.state == .paused { dm.resumeDownload(item) }
    }

    /// "3 of 12 · 45%" for the downloading header — how far the whole queue has got.
    private func overallProgress(_ items: [DownloadItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let average = items.map(\.progress).reduce(0, +) / Double(items.count)
        return "\(items.count) · \(Int(average * 100))%"
    }

    private func watchedCount(_ group: MediaGroup, moduleId: String, aniListID: Int?) -> Int {
        group.items.filter {
            continueWatching.isWatched(aniListID: aniListID ?? $0.aniListID, moduleId: moduleId,
                                       mediaTitle: group.mediaTitle, episodeNumber: $0.episodeNumber)
        }.count
    }

    private func readCount(_ group: MangaGroup) -> Int {
        group.items.filter { mangaProgress.isChapterRead(mangaHref: group.id, chapterHref: $0.chapterHref) }.count
    }

    // MARK: - Body

    private var hasAnything: Bool { !dm.items.isEmpty || !mdm.items.isEmpty }

    private func hasVisibleResults(_ kind: KindFilter) -> Bool {
        (kind.showsAnime && (!inProgress.isEmpty || !failed.isEmpty || !moduleGroups.isEmpty))
            || (kind.showsManga && (!mangaInProgress.isEmpty || !mangaFailed.isEmpty || !mangaModuleGroups.isEmpty))
    }

    var body: some View {
        NavigationStack {
            Group {
                if !hasAnything {
                    ContentUnavailableView(
                        "downloads.no_downloads",
                        systemImage: "arrow.down.circle",
                        description: Text("downloads.episodes_and_chapters_you_download")
                    )
                    .fullScreenState()
                } else {
                    if usesWide { wide } else if usesWall { wall } else { list }
                }
            }
            #if os(iOS)
            .modifier(DownloadsBar(isWall: usesWall || usesWide, hasItems: hasAnything, sortOrder: $sortOrder) { wallSearchButton })
            #else
            .navigationTitle("common.downloads")
            .modifier(DarkBars(isActive: usesWide || usesWall))
            .modifier(SortToolbar(isShown: hasAnything, sortOrder: $sortOrder))
            #endif
            // Re-measured whenever something finishes or is removed, off the main thread: an
            // HLS download is thousands of segment files.
            .task(id: storageKey) {
                storage = await StorageUsage.measure()
            }
            .alert(
                pendingGroupDelete.map { String(localized: "common.delete_name_confirm \($0.title)") } ?? String(localized: "common.delete"),
                isPresented: Binding(
                    get: { pendingGroupDelete != nil },
                    set: { if !$0 { pendingGroupDelete = nil } }
                ),
                presenting: pendingGroupDelete
            ) { pending in
                Button("common.delete", role: .destructive) {
                    pending.delete()
                    pendingGroupDelete = nil
                }
                Button("common.cancel", role: .cancel) { pendingGroupDelete = nil }
            } message: { pending in
                Text(pending.unit == "chapter"
                     ? String(localized: "downloads.removes_downloaded_chapters \(pending.count)")
                     : String(localized: "downloads.removes_downloaded_episodes \(pending.count)"))
            }
        }
    }

    private var list: some View {
        List {
            overviewSection

            if !hasVisibleResults(kindFilter) {
                Section {
                    nothingToShow(kindFilter)
                }
                .listRowBackground(Color.clear)
            }

            if showsAnime { animeSections }
            if showsManga { mangaSections }
        }
        .softScrollEdges()
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
        .searchable(text: $searchText, prompt: String(localized: "downloads.search_downloads"))
        .animation(.default, value: kindFilter)
    }

    private var storageKey: String {
        let anime = dm.items.filter { $0.state == .completed }.count
        let manga = mdm.items.filter { $0.state == .completed }.count
        return "\(dm.items.count)-\(anime)-\(mdm.items.count)-\(manga)"
    }

    // MARK: - Overview (storage + kind filter)

    @ViewBuilder
    private var overviewSection: some View {
        Section {
            StorageSummaryRow(
                usage: storage,
                episodeCount: dm.items.filter { $0.state == .completed }.count,
                chapterCount: mdm.items.filter { $0.state == .completed }.count
            )
            // Only worth a control once both kinds are on the device.
            if !dm.items.isEmpty && !mdm.items.isEmpty {
                Picker("downloads.show", selection: $kindFilter) {
                    ForEach(KindFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            }
        }
    }

    // MARK: - A downloaded title: its page and menu

    private func snapshot(of group: MediaGroup, moduleId: String) -> DownloadedMediaSnapshot {
        DownloadedMediaSnapshotStore.shared.snapshot(mediaTitle: group.mediaTitle, moduleId: moduleId)
            ?? DownloadedMediaSnapshotStore.shared.backfill(mediaTitle: group.mediaTitle, moduleId: moduleId, items: group.items)
    }

    /// The saved poster first: the remote one doesn't load offline, which is exactly when this
    /// tab gets used.
    private func posterURL(of group: MediaGroup, snapshot: DownloadedMediaSnapshot) -> String {
        snapshot.posterFile
            .map { DownloadedMediaSnapshotStore.shared.localFileURL(in: snapshot, relative: $0).absoluteString }
            ?? group.imageUrl
    }

    private func page(of group: MediaGroup, snapshot: DownloadedMediaSnapshot, moduleId: String) -> some View {
        DetailView(
            item: SearchItem(title: snapshot.mediaTitle, image: posterURL(of: group, snapshot: snapshot),
                             href: group.items.first?.detailHref ?? ""),
            offlineSnapshot: snapshot,
            moduleId: moduleId,
            aniListID: snapshot.aniListID
        )
        .task {
            // One-shot auto-upgrade for snapshots written by the pre-v2 enrichment pipeline.
            // Fire-and-forget: the view renders whatever's on disk now and re-renders when the
            // upgrade persists.
            if snapshot.schemaVersion < DownloadedMediaSnapshot.currentSchemaVersion {
                await DownloadedMediaSnapshotStore.shared.reenrichIfStale(mediaKey: snapshot.mediaKey)
            }
        }
    }

    private func page(of group: MangaGroup) -> some View {
        MangaDetailView(
            item: SearchItem(title: group.mangaTitle, image: group.coverImage, href: group.id),
            offlineChapters: mdm.downloadedChapters(forMangaHref: group.id),
            moduleId: group.moduleId.isEmpty ? nil : group.moduleId)
    }

    private func askToDelete(_ group: MediaGroup) {
        pendingGroupDelete = PendingGroupDelete(title: group.mediaTitle, count: group.items.count, unit: "episode") {
            dm.removeAll(group.items)
        }
    }

    private func askToDelete(_ group: MangaGroup) {
        pendingGroupDelete = PendingGroupDelete(title: group.mangaTitle, count: group.items.count, unit: "chapter") {
            mdm.removeAll(group.items)
        }
    }

    @ViewBuilder
    private func groupMenu(_ group: MediaGroup) -> some View {
        FullTitleMenuItems(group.mediaTitle)
        if let file = group.items.lazy.compactMap({ dm.fileURL(for: $0) }).first {
            DownloadFolderMenuItem(file: file)
        }
        Button(role: .destructive) { askToDelete(group) } label: {
            Label("downloads.delete_episodes \(group.items.count)", icon: "trash")
        }
    }

    @ViewBuilder
    private func groupMenu(_ group: MangaGroup) -> some View {
        FullTitleMenuItems(group.mangaTitle)
        Button(role: .destructive) { askToDelete(group) } label: {
            Label("downloads.delete_chapters \(group.items.count)", icon: "trash")
        }
    }

    @ViewBuilder
    private func progressMenu(_ item: DownloadItem) -> some View {
        if item.state != .downloading {
            Button { dm.prioritize(item) } label: {
                Label("downloads.download_next", icon: "arrow.up.to.line")
            }
        }
        if item.state == .paused {
            Button { dm.resumeDownload(item) } label: { Label("downloads.resume", icon: "play.fill") }
        } else {
            Button { dm.pause(item) } label: { Label("downloads.pause", icon: "pause.fill") }
        }
        Button(role: .destructive) { dm.remove(item) } label: {
            Label("downloads.cancel_download", icon: "xmark")
        }
    }

    // MARK: - Poster wall

    private var usesWide: Bool {
        DetailLayoutSetting.usesCinematic(enabled: !fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    private var usesWall: Bool {
        DetailLayoutSetting.usesFullScreen(enabled: fullScreenLayout, wide: fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    /// The wall on an iPad or a Mac.
    private var isWallWide: Bool {
        DetailLayoutSetting.usesCinematic(enabled: fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    /// One downloaded title on the wall, a show or a manga.
    private struct WallTitle: Identifiable {
        let id: String
        let title: String
        let imageURL: String
        /// The show's wide artwork, kept with its downloads.
        var wideURL: String?
        /// For its logo.
        var media: Media?
        let progressText: String
        let fraction: Double
        let date: Date
        let page: () -> AnyView
        let menu: () -> AnyView
    }

    private func wallTitles(_ kind: KindFilter) -> [WallTitle] {
        var titles: [WallTitle] = []
        if kind.showsAnime {
            for module in moduleGroups {
                for group in module.mediaGroups {
                    let snap = snapshot(of: group, moduleId: module.id)
                    let watched = watchedCount(group, moduleId: module.id, aniListID: snap.aniListID)
                    titles.append(WallTitle(
                        id: "\(module.id)/\(group.id)", title: group.mediaTitle, imageURL: posterURL(of: group, snapshot: snap),
                        wideURL: snap.bannerFile.map { DownloadedMediaSnapshotStore.shared.localFileURL(in: snap, relative: $0).absoluteString },
                        media: snap.aniListID.flatMap {
                            LocalLibraryManager.lightweightMedia(aniListID: $0, malID: nil, title: group.mediaTitle, imageUrl: "",
                                                                 episodes: nil, localSource: nil)
                        },
                        progressText: watched == 0 ? String(localized: "downloads.episodes_count \(group.items.count)")
                                                   : String(localized: "downloads.count_of_watched \(watched) \(group.items.count)"),
                        fraction: Double(watched) / Double(max(group.items.count, 1)), date: group.lastDownloaded,
                        page: { AnyView(page(of: group, snapshot: snap, moduleId: module.id)) },
                        menu: { AnyView(groupMenu(group)) }))
                }
            }
        }
        if kind.showsManga {
            for module in mangaModuleGroups {
                for group in module.mangaGroups {
                    let read = readCount(group)
                    titles.append(WallTitle(
                        id: "\(module.id)/\(group.id)", title: group.mangaTitle, imageURL: group.coverImage,
                        progressText: read == 0 ? String(localized: "downloads.chapters_count \(group.items.count)")
                                                : String(localized: "downloads.count_of_read \(read) \(group.items.count)"),
                        fraction: Double(read) / Double(max(group.items.count, 1)), date: group.lastDownloaded,
                        page: { AnyView(page(of: group)) },
                        menu: { AnyView(groupMenu(group)) }))
                }
            }
        }
        return sortGroups(titles, title: \.title, date: \.date)
    }

    /// The page of an iPad and a Mac, built like Home: the title downloaded last over its artwork,
    /// what's coming in, then every title as a poster.
    private var wide: some View {
        let titles = wallTitles(kindFilter)
        let lead = isSearchingWall || !searchText.isEmpty ? nil : titles.max { $0.date < $1.date }
        return WideWall(heroID: lead?.id) {
            if let lead { WideArtwork(imageURL: lead.imageURL, wideURL: lead.wideURL, media: lead.media) }
        } hero: {
            if let lead {
                VStack(alignment: .leading, spacing: 16) {
                    Group {
                        if let media = lead.media {
                            TVDBTitleLogoView(media: media, maxHeight: 150, maxWidth: 460, alignment: .leading,
                                              fallbackFont: .largeTitle.weight(.heavy))
                        } else {
                            Text(lead.title).font(.largeTitle.weight(.heavy)).lineLimit(3)
                        }
                    }
                    .frame(maxWidth: 460, alignment: .leading)
                    WideProgressLine(text: lead.progressText, fraction: lead.fraction > 0 ? lead.fraction : nil)
                    NavigationLink { lead.page() } label: {
                        WideCapsuleLabel(title: String(localized: "library.open"), icon: "arrow.up.right")
                    }
                    .pressable()
                }
            }
        } rows: {
            wideControls
            VStack(spacing: 0) { wallActive(kindFilter) }
            if titles.isEmpty, !hasVisibleResults(kindFilter) { nothingToShow(kindFilter).frame(maxWidth: .infinity, minHeight: 320) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)], spacing: 24) {
                ForEach(titles) { title in
                    NavigationLink { title.page() } label: { wideCard(title) }
                        .buttonStyle(PressStyle())
                        .contextMenu { title.menu() }
                }
            }
            .padding(.horizontal, CinematicMetrics.margin)
            VStack(spacing: 0) { wallFailed(kindFilter) }
            StorageSummaryRow(
                usage: storage,
                episodeCount: dm.items.filter { $0.state == .completed }.count,
                chapterCount: mdm.items.filter { $0.state == .completed }.count,
                animeColor: .white
            )
            .frame(maxWidth: 560)
            .padding(.horizontal, CinematicMetrics.margin)
        }
        #if os(macOS)
        .searchable(text: $searchText, prompt: String(localized: "downloads.search_downloads"))
        #endif
    }

    private func wideCard(_ title: WallTitle) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            CompactPosterCard(title: title.title) {
                CachedAsyncImage(urlString: title.imageURL)
                    .overlay(alignment: .bottomLeading) {
                        if title.fraction > 0 {
                            GeometryReader { geo in
                                Rectangle().fill(.white).frame(width: geo.size.width * min(title.fraction, 1), height: 4)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                        }
                    }
            }
            Text(title.progressText)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
        }
    }

    private var wideControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            if isSearchingWall {
                WallSearchField(prompt: "downloads.search_downloads", text: $searchText).frame(maxWidth: 480)
            }
            #endif
            if hasKinds {
                Picker("common.downloads", selection: $kindFilter) {
                    ForEach(KindFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
            }
        }
        .padding(.horizontal, CinematicMetrics.margin)
    }

    /// The kinds are tabs only when there's more than one of them, and a search has no others beside it.
    private var hasKinds: Bool { !dm.items.isEmpty && !mdm.items.isEmpty }

    private var wall: some View {
        GeometryReader { geo in
            let size = CGSize(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
            SidewaysPager(ids: hasKinds && !isSearchingWall && searchText.isEmpty ? KindFilter.allCases : [kindFilter],
                          selection: $kindFilter, size: size) { wallPage($0, in: geo) }
                .ignoresSafeArea(edges: isWallWide ? .vertical : .all)
                .overlay(alignment: .top) { wallHeader(topInset: geo.safeAreaInsets.top) }
        }
        .background(ArtworkGround(imageURL: wallTitles(kindFilter).last?.imageURL ?? ""))
        .environment(\.colorScheme, .dark)
        .environment(\.usesFullScreenStates, true)
        #if os(macOS)
        .searchable(text: $searchText, prompt: String(localized: "downloads.search_downloads"))
        #endif
    }

    private func wallPage(_ kind: KindFilter, in geo: GeometryProxy) -> some View {
        let titles = wallTitles(kind)
        let isActive = (kind.showsAnime && !inProgress.isEmpty) || (kind.showsManga && !mangaInProgress.isEmpty)
        let hasFailed = (kind.showsAnime && !failed.isEmpty) || (kind.showsManga && !mangaFailed.isEmpty)
        return ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                if isActive || titles.isEmpty {
                    // Nothing here to run under the bar and the header.
                    Color.clear.frame(height: geo.safeAreaInsets.top + 52)
                }
                if isActive { wallActive(kind) }
                if !titles.isEmpty {
                    PosterWall(items: titles, id: \.id, width: geo.size.width,
                               // Leaves the space summary its room above the tab bar.
                               fillHeight: isActive || hasFailed ? 0 : geo.safeAreaInsets.top + geo.size.height - 112,
                               isWide: isWallWide) { title, size, isLead in
                        NavigationLink { title.page() } label: {
                            PosterWallTile(title: title.title, imageURL: title.imageURL, isWide: isWallWide,
                                           media: title.media, wideURL: title.wideURL, size: size, isLead: isLead,
                                           progressText: title.progressText,
                                           fraction: title.fraction > 0 ? title.fraction : nil,
                                           startsPage: isLead && !isActive)
                        }
                        .buttonStyle(FullScreenPageStyle())
                        .accessibilityLabel(Text(verbatim: "\(title.title), \(title.progressText)"))
                        .contextMenu { title.menu() }
                    }
                } else if !hasVisibleResults(kind) {
                    nothingToShow(kind)
                        .frame(minHeight: geo.size.height * 0.7)
                }
                wallFailed(kind)
                StorageSummaryRow(
                    usage: storage,
                    episodeCount: dm.items.filter { $0.state == .completed }.count,
                    chapterCount: mdm.items.filter { $0.state == .completed }.count,
                    animeColor: .white
                )
                .padding(FullScreenMetrics.margin)
            }
            .padding(.bottom, geo.safeAreaInsets.bottom)
            .reportsScrolled(past: isActive ? 10 : 220, to: $scrolledWalls.contains(kind))
        }
        .hideScrollEdgeEffect()
        .id(searchText.isEmpty)
        .background(ArtworkGround(imageURL: titles.last?.imageURL ?? ""))
    }

    /// The kinds as words with the space they take, or the search field.
    private func wallHeader(topInset: CGFloat) -> some View {
        Group {
            if isSearchingWall {
                WallSearchField(prompt: "downloads.search_downloads", text: $searchText)
            } else {
                HStack(spacing: 24) {
                    if hasKinds {
                        ForEach(KindFilter.allCases) { kind in
                            Button {
                                withAnimation(.easeInOut(duration: 0.22)) { kindFilter = kind }
                            } label: {
                                Text(kind.title)
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(.white.opacity(kindFilter == kind ? 1 : 0.6))
                                    .frame(height: 44)
                                    .contentShape(Rectangle())
                            }
                            .pressable()
                            .accessibilityAddTraits(kindFilter == kind ? .isSelected : [])
                        }
                        Spacer(minLength: 0)
                    }
                    if let storage {
                        Text(StorageSummaryRow.format(storage.totalBytes))
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer(minLength: 0)
                }
                .shadow(color: .black.opacity(0.4), radius: 4)
                .frame(height: 44)
            }
        }
        .padding(.horizontal, FullScreenMetrics.margin)
        .wallHeaderShade(topInset: topInset, isScrolled: scrolledWalls.contains(kindFilter))
    }

    /// What's downloading: each one's artwork fills with colour from the left as it comes in.
    @ViewBuilder private func wallActive(_ kind: KindFilter) -> some View {
        if kind.showsAnime, !inProgress.isEmpty {
            wallSectionHeader(String(localized: "downloads.downloading"), detail: overallProgress(inProgress),
                              actions: downloadingActions(active: inProgress.filter { $0.state != .paused },
                                                          paused: inProgress.filter { $0.state == .paused }))
            VStack(spacing: 2) {
                ForEach(inProgress) { item in
                    let isPaused = item.state == .paused
                    DownloadBand(title: item.mediaTitle,
                                 subtitle: item.episodeTitle ?? String(localized: "common.episode \(item.episodeNumber)"),
                                 imageURL: item.imageUrl, progress: item.progress, isWaiting: item.state == .pending,
                                 button: (isPaused ? "play.fill" : "pause.fill",
                                          isPaused ? String(localized: "downloads.resume") : String(localized: "downloads.pause"),
                                          { if isPaused { dm.resumeDownload(item) } else { dm.pause(item) } }))
                        .contextMenu { progressMenu(item) }
                }
            }
            .padding(.bottom, 2)
        }
        if kind.showsManga, !mangaInProgress.isEmpty {
            wallSectionHeader(String(localized: "downloads.downloading_manga"), detail: nil, actions: [
                .init(title: String(localized: "downloads.cancel_all"), systemImage: "xmark", isDestructive: true) {
                    mdm.removeAll(mangaInProgress)
                }
            ])
            VStack(spacing: 2) {
                ForEach(mangaInProgress) { item in
                    DownloadBand(title: item.mangaTitle, subtitle: item.chapterName, imageURL: item.coverImage,
                                 progress: item.progress, isWaiting: item.state == .pending,
                                 button: ("xmark", String(localized: "downloads.cancel_download"), { mdm.remove(item) }))
                }
            }
            .padding(.bottom, 2)
        }
    }

    @ViewBuilder private func wallFailed(_ kind: KindFilter) -> some View {
        if kind.showsAnime, !failed.isEmpty {
            wallSectionHeader(String(localized: "downloads.failed"), detail: "\(failed.count)", actions: [
                .init(title: String(localized: "downloads.retry_all"), systemImage: "arrow.clockwise") { dm.retryAll(failed) },
                .init(title: String(localized: "downloads.clear_all"), systemImage: "trash", isDestructive: true) { dm.removeAll(failed) }
            ])
            VStack(spacing: 2) {
                ForEach(failed) { item in
                    DownloadBand(title: item.mediaTitle,
                                 subtitle: item.episodeTitle ?? String(localized: "common.episode \(item.episodeNumber)"),
                                 imageURL: item.imageUrl, progress: 0,
                                 error: item.error ?? String(localized: "downloads.download_failed"),
                                 button: ("arrow.clockwise", String(localized: "common.retry"), { dm.retry(item) }))
                        .contextMenu { failedMenu(error: item.error) { dm.remove(item) } }
                }
            }
        }
        if kind.showsManga, !mangaFailed.isEmpty {
            wallSectionHeader(String(localized: "downloads.failed_manga"), detail: "\(mangaFailed.count)", actions: [
                .init(title: String(localized: "downloads.retry_all"), systemImage: "arrow.clockwise") { mdm.retryAll(mangaFailed) },
                .init(title: String(localized: "downloads.clear_all"), systemImage: "trash", isDestructive: true) { mdm.removeAll(mangaFailed) }
            ])
            VStack(spacing: 2) {
                ForEach(mangaFailed) { item in
                    DownloadBand(title: item.mangaTitle, subtitle: item.chapterName, imageURL: item.coverImage, progress: 0,
                                 error: item.error ?? String(localized: "downloads.download_failed"),
                                 button: ("arrow.clockwise", String(localized: "common.retry"), { mdm.retry(item) }))
                        .contextMenu { failedMenu(error: item.error) { mdm.remove(item) } }
                }
            }
        }
    }

    /// The whole error, which the band has no room for, and Delete.
    @ViewBuilder
    private func failedMenu(error: String?, delete: @escaping () -> Void) -> some View {
        if let error {
            Text(error)
            Button { Clipboard.copy(error) } label: { Label("shared.copy_error", icon: "doc.on.doc") }
        }
        Button(role: .destructive, action: delete) { Label("common.delete", icon: "trash") }
    }

    private func wallSectionHeader(_ title: String, detail: String?, actions: [SectionAction]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 22, weight: .heavy)).tracking(-0.4)
            if let detail {
                Text(detail).font(.system(size: 15, weight: .semibold)).monospacedDigit().opacity(0.7)
            }
            Spacer()
            Menu {
                ForEach(actions) { action in
                    Button(role: action.isDestructive ? .destructive : nil, action: action.run) {
                        Label(action.title, icon: action.systemImage ?? "circle")
                    }
                }
            } label: {
                IconView("ellipsis")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("player.more_settings")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, FullScreenMetrics.margin)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var wallSearchButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isSearchingWall.toggle()
                if !isSearchingWall { searchText = "" }
            }
        } label: {
            IconView(isSearchingWall ? "xmark" : "magnifyingglass").font(.system(size: 17, weight: .semibold))
        }
        .accessibilityLabel(isSearchingWall ? LocalizedStringKey("common.cancel") : LocalizedStringKey("common.search"))
    }

    @ViewBuilder private func nothingToShow(_ kind: KindFilter) -> some View {
        if searchText.isEmpty {
            ContentUnavailableView(
                kind == .manga ? "downloads.no_manga_downloads" : "downloads.no_anime_downloads",
                systemImage: kind == .manga ? "book.closed" : "play.rectangle",
                description: Text("downloads.nothing_of_this_kind_has")
            )
        } else {
            ContentUnavailableView.search(text: searchText)
        }
    }

    // MARK: - Anime sections

    @ViewBuilder
    private var animeSections: some View {
        // Downloading / Pending / Paused
        if !inProgress.isEmpty {
            let active = inProgress.filter { $0.state != .paused }
            let paused = inProgress.filter { $0.state == .paused }
            Section {
                ForEach(inProgress) { item in
                    DownloadProgressRow(item: item)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { dm.remove(item) } label: {
                                Label("common.cancel", icon: "xmark")
                            }
                            .tint(.red)
                        }
                        .swipeActions(edge: .leading) {
                            if item.state == .paused {
                                Button { dm.resumeDownload(item) } label: {
                                    Label("downloads.resume", icon: "play.fill")
                                }
                                .tint(.blue)
                            } else {
                                Button { dm.pause(item) } label: {
                                    Label("downloads.pause", icon: "pause.fill")
                                }
                                .tint(.orange)
                            }
                            if item.state == .pending {
                                Button { dm.prioritize(item) } label: {
                                    Label("downloads.download_next", icon: "arrow.up.to.line")
                                }
                                .tint(.indigo)
                            }
                        }
                        .contextMenu { progressMenu(item) }
                }
            } header: {
                sectionHeader(String(localized: "downloads.downloading"), detail: overallProgress(inProgress),
                              actions: downloadingActions(active: active, paused: paused))
            }
        }

        // Completed — grouped module → media → episodes
        ForEach(moduleGroups) { moduleGroup in
            Section {
                ForEach(moduleGroup.mediaGroups) { mediaGroup in
                    let snap = snapshot(of: mediaGroup, moduleId: moduleGroup.id)
                    let posterURLString = posterURL(of: mediaGroup, snapshot: snap)
                    let deleteGroup = { askToDelete(mediaGroup) }
                    NavigationLink {
                        page(of: mediaGroup, snapshot: snap, moduleId: moduleGroup.id)
                    } label: {
                        MediaGroupRow(
                            mediaTitle: mediaGroup.mediaTitle,
                            imageUrl: posterURLString,
                            count: mediaGroup.items.count,
                            completedCount: watchedCount(mediaGroup, moduleId: moduleGroup.id, aniListID: snap.aniListID),
                            numbers: mediaGroup.items.map { Double($0.episodeNumber) },
                            metadata: [snap.format, snap.seasonYear.map(String.init)].compactMap { $0 }
                        )
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive, action: deleteGroup) {
                            Label("common.delete", icon: "trash")
                        }
                        .tint(.red)
                    }
                    .contextMenu { groupMenu(mediaGroup) }
                }
            } header: {
                ModuleSectionHeader(
                    name: moduleGroup.moduleName,
                    iconUrl: moduleGroup.iconUrl,
                    iconData: moduleGroup.iconData,
                    count: moduleGroup.mediaGroups.count
                )
            }
        }

        // Failed
        if !failed.isEmpty {
            Section {
                ForEach(failed) { item in
                    DownloadProgressRow(item: item)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { dm.remove(item) } label: {
                                Label("common.delete", icon: "trash")
                            }
                            .tint(.red)
                        }
                        .swipeActions(edge: .leading) {
                            Button { dm.retry(item) } label: {
                                Label("common.retry", icon: "arrow.clockwise")
                            }
                            .tint(.blue)
                        }
                }
            } header: {
                sectionHeader(String(localized: "downloads.failed"), detail: "\(failed.count)", actions: [
                    .init(title: String(localized: "downloads.retry_all")) { dm.retryAll(failed) },
                    .init(title: String(localized: "downloads.clear_all"), isDestructive: true) { dm.removeAll(failed) }
                ])
            }
        }
    }

    // MARK: - Manga sections

    @ViewBuilder
    private var mangaSections: some View {
        // Manga — in progress
        if !mangaInProgress.isEmpty {
            Section {
                ForEach(mangaInProgress) { item in
                    MangaDownloadProgressRow(item: item)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { mdm.remove(item) } label: {
                                Label("common.cancel", icon: "xmark")
                            }.tint(.red)
                        }
                }
            } header: {
                let average = mangaInProgress.map(\.progress).reduce(0, +) / Double(mangaInProgress.count)
                sectionHeader(String(localized: "downloads.downloading_manga"), detail: "\(mangaInProgress.count) · \(Int(average * 100))%", actions: [
                    .init(title: String(localized: "downloads.cancel_all"), isDestructive: true) {
                        mdm.removeAll(mangaInProgress)
                    }
                ])
            }
        }

        // Manga — completed (module → manga → chapters)
        ForEach(mangaModuleGroups) { moduleGroup in
            Section {
                ForEach(moduleGroup.mangaGroups) { g in
                    let deleteGroup = { askToDelete(g) }
                    NavigationLink {
                        page(of: g)
                    } label: {
                        MediaGroupRow(
                            mediaTitle: g.mangaTitle, imageUrl: g.coverImage,
                            count: g.items.count, unit: "chapter",
                            completedCount: readCount(g),
                            numbers: g.items.map(\.chapterNumber))
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive, action: deleteGroup) {
                            Label("common.delete", icon: "trash")
                        }
                        .tint(.red)
                    }
                    .contextMenu { groupMenu(g) }
                }
            } header: {
                ModuleSectionHeader(name: moduleGroup.moduleName, iconUrl: moduleGroup.iconUrl,
                                    iconData: moduleGroup.iconData, count: moduleGroup.mangaGroups.count)
            }
        }

        // Manga — failed
        if !mangaFailed.isEmpty {
            Section {
                ForEach(mangaFailed) { item in
                    MangaDownloadProgressRow(item: item)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { mdm.remove(item) } label: {
                                Label("common.delete", icon: "trash")
                            }.tint(.red)
                        }
                        .swipeActions(edge: .leading) {
                            Button { mdm.retry(item) } label: {
                                Label("common.retry", icon: "arrow.clockwise")
                            }
                            .tint(.blue)
                        }
                }
            } header: {
                sectionHeader(String(localized: "downloads.failed_manga"), detail: "\(mangaFailed.count)", actions: [
                    .init(title: String(localized: "downloads.retry_all")) { mdm.retryAll(mangaFailed) },
                    .init(title: String(localized: "downloads.clear_all"), isDestructive: true) {
                        mdm.removeAll(mangaFailed)
                    }
                ])
            }
        }
    }
}

// MARK: - Storage

/// Space the downloads take, and what's left on the device. Measured off the main actor.
private struct StorageUsage: Equatable {
    let animeBytes: Int
    let mangaBytes: Int
    let freeBytes: Int?

    var totalBytes: Int { animeBytes + mangaBytes }

    static func measure() async -> StorageUsage {
        await Task.detached(priority: .utility) {
            let docs = AppDirectories.documents
            let free = (try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
            return StorageUsage(
                animeBytes: directorySize(docs.appendingPathComponent("Downloads", isDirectory: true)),
                mangaBytes: directorySize(docs.appendingPathComponent("MangaDownloads", isDirectory: true)),
                freeBytes: free.map { Int($0) })
        }.value
    }

    /// Same walk as `DownloadManager.sizeOfDirectory`, which is main-actor bound.
    private static func directorySize(_ url: URL) -> Int {
        let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == false else { continue }
            total += values.fileSize ?? 0
        }
        return total
    }
}

private struct StorageSummaryRow: View {
    let usage: StorageUsage?
    let episodeCount: Int
    let chapterCount: Int
    var animeColor = Color.accentColor

    static func format(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private var countsLine: String {
        var parts: [String] = []
        if episodeCount > 0 { parts.append(String(localized: "downloads.episodes_count \(episodeCount)")) }
        if chapterCount > 0 { parts.append(String(localized: "downloads.chapters_count \(chapterCount)")) }
        return parts.isEmpty ? String(localized: "downloads.nothing_finished_yet") : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                IconView("internaldrive")
                    .foregroundStyle(.secondary)
                Text(usage.map { Self.format($0.totalBytes) } ?? String(localized: "downloads.measuring"))
                    .font(.headline)
                    .monospacedDigit()
                Spacer()
                if let free = usage?.freeBytes {
                    Text("downloads.free \(Self.format(free))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if let usage, let free = usage.freeBytes, usage.totalBytes + free > 0 {
                let capacity = Double(usage.totalBytes + free)
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        Rectangle().fill(animeColor)
                            .frame(width: geo.size.width * Double(usage.animeBytes) / capacity)
                        Rectangle().fill(Color.orange)
                            .frame(width: geo.size.width * Double(usage.mangaBytes) / capacity)
                        Spacer(minLength: 0)
                    }
                    .background(Color.secondary.opacity(0.18))
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
            HStack(spacing: 12) {
                Text(countsLine)
                Spacer()
                if let usage, usage.animeBytes > 0, usage.mangaBytes > 0 {
                    legend(color: animeColor, label: String(localized: "downloads.anime \(Self.format(usage.animeBytes))"))
                    legend(color: .orange, label: String(localized: "downloads.manga \(Self.format(usage.mangaBytes))"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .animation(.default, value: usage)
    }

    private func legend(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).monospacedDigit()
        }
    }
}

// MARK: - Module Section Header

private struct ModuleSectionHeader: View {
    let name: String
    let iconUrl: String?
    let iconData: String?
    var count: Int?

    var body: some View {
        HStack(spacing: 6) {
            CachedAsyncImage(urlString: iconUrl ?? "", base64String: iconData)
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(name)
            if let count {
                Spacer()
                Text("common.titles \(count)")
                    .textCase(nil)
                    .font(.caption)
            }
        }
    }
}

// MARK: - Media Group Row

private struct MediaGroupRow: View {
    let mediaTitle: String
    let imageUrl: String
    let count: Int
    var unit: String = "episode"
    /// How many of the downloaded ones have been watched / read.
    var completedCount: Int = 0
    /// Episode or chapter numbers on disk, for the "Ep 1–12" range line.
    var numbers: [Double] = []
    /// Short facts to show beside the range, e.g. format and year.
    var metadata: [String] = []

    private var fraction: Double { count > 0 ? Double(completedCount) / Double(count) : 0 }

    private func display(_ n: Double) -> String {
        n.rounded() == n ? String(Int(n)) : String(n)
    }

    /// "Ep 1–12" when the numbers run without gaps, otherwise the first and last with a count.
    private var rangeLine: String? {
        let sorted = Array(Set(numbers)).sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        let prefix = unit == "chapter" ? String(localized: "common.ch") : String(localized: "downloads.ep")
        if first == last { return "\(prefix) \(display(first))" }
        return "\(prefix) \(display(first))–\(display(last))"
    }

    var body: some View {
        HStack(spacing: 14) {
            CachedAsyncImage(urlString: imageUrl)
                .aspectRatio(2 / 3, contentMode: .fill)
                .frame(width: 68, height: 102)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)

            VStack(alignment: .leading, spacing: 6) {
                CardTitle(mediaTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(([ unit == "chapter" ? String(localized: "downloads.chapters_count \(count)")
                                            : String(localized: "downloads.episodes_count \(count)"), rangeLine ].compactMap { $0 } + metadata)
                        .joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    ProgressView(value: fraction)
                        .tint(completedCount == count ? .green : .accentColor)
                        .frame(maxWidth: 130)
                    if completedCount == count {
                        Label(unit == "chapter" ? String(localized: "downloads.all_read") : String(localized: "downloads.all_watched"),
                              icon: "checkmark.circle.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.green)
                    } else {
                        Text(unit == "chapter" ? String(localized: "downloads.count_of_read \(completedCount) \(count)")
                                              : String(localized: "downloads.count_of_watched \(completedCount) \(count)"))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2.weight(.medium))
                .monospacedDigit()
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Progress Row (downloading / pending / failed)

private struct DownloadProgressRow: View {
    @State private var errorExpanded = false
    let item: DownloadItem

    var body: some View {
        HStack(spacing: 12) {
            CachedAsyncImage(urlString: item.imageUrl)
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.mediaTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(item.episodeTitle ?? String(localized: "common.episode \(item.episodeNumber)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                switch item.state {
                case .downloading:
                    HStack(spacing: 8) {
                        ProgressView(value: item.progress)
                            .tint(.accentColor)
                        Text("\(Int(item.progress * 100))%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                case .pending:
                    Text("downloads.waiting")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .paused:
                    HStack(spacing: 8) {
                        ProgressView(value: item.progress)
                            .tint(.secondary)
                        Text("downloads.paused \(Int(item.progress * 100))")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                case .failed:
                    HStack {
                        // Two lines truncates the part that identifies the failure — the URL or
                        // the segment that 404'd. Tap to read it in full, long-press to copy it
                        // somewhere useful.
                        Text(item.error ?? String(localized: "downloads.download_failed"))
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(errorExpanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: errorExpanded)
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.15)) { errorExpanded.toggle() }
                            }
                            .copyErrorContextMenu(item.error)
                        Spacer()
                        Button {
                            DownloadManager.shared.retry(item)
                        } label: {
                            Label("common.retry", icon: "arrow.clockwise")
                                .font(.caption2.bold())
                                .foregroundStyle(AppTint.mark)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppTint.mark.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                default:
                    EmptyView()
                }
            }

            Spacer()

            switch item.state {
            case .downloading, .pending:
                stateButton("pause.fill", label: "downloads.pause") { DownloadManager.shared.pause(item) }
            case .paused:
                stateButton("play.fill", label: "downloads.resume") { DownloadManager.shared.resumeDownload(item) }
            case .failed:
                IconView("exclamationmark.triangle.fill").foregroundStyle(.red)
            default:
                EmptyView()
            }
        }
    }

    private func stateButton(_ icon: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon)
                .font(.subheadline.weight(.bold))
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .pressable()
        .accessibilityLabel(label)
    }
}

// MARK: - Progress band (the wall's downloading / failed row)

/// One download across the screen: its artwork in grey, filled with colour from the left as far as
/// it has got.
private struct DownloadBand: View {
    let title: String
    let subtitle: String
    let imageURL: String
    let progress: Double
    var isWaiting = false
    var error: String?
    let button: (icon: String, label: String, run: () -> Void)
    @Environment(\.cinematicRows) private var isWide

    var body: some View {
        Color(white: 0.1)
            .overlay { CachedAsyncImage(urlString: imageURL).saturation(0).opacity(0.35) }
            .overlay {
                CachedAsyncImage(urlString: imageURL)
                    .mask(alignment: .leading) {
                        GeometryReader { geo in
                            Rectangle().frame(width: geo.size.width * min(max(progress, 0), 1))
                        }
                    }
                    .animation(.linear(duration: 0.4), value: progress)
            }
            .overlay { Color.black.opacity(0.5) }
            .overlay {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                        Text(subtitle).font(.system(size: 14, weight: .semibold)).opacity(0.85).lineLimit(1)
                        if let error {
                            Text(error)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color(red: 1, green: 0.55, blue: 0.5))
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                    if error == nil {
                        Group {
                            if isWaiting {
                                Text("downloads.waiting").font(.system(size: 14, weight: .semibold)).opacity(0.85)
                            } else {
                                Text("\(Int(progress * 100))%").font(.system(size: 24, weight: .heavy)).monospacedDigit()
                            }
                        }
                        .fixedSize()
                    }
                    Button(action: button.run) {
                        IconView(button.icon)
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    .pressable()
                    .accessibilityLabel(Text(verbatim: button.label))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, FullScreenMetrics.margin)
            }
            .frame(height: isWide ? 88 : 108)
            .clipShape(RoundedRectangle(cornerRadius: isWide ? 14 : 0, style: .continuous))
            .padding(.horizontal, isWide ? CinematicMetrics.margin : 0)
            .padding(.vertical, isWide ? 4 : 0)
            .contentShape(Rectangle())
    }
}

#if os(iOS)
/// The list's title and sort button, or over the wall a clear bar with white ones.
private struct DownloadsBar<Search: View>: ViewModifier {
    let isWall: Bool
    let hasItems: Bool
    @Binding var sortOrder: DownloadsView.SortOrder
    @ViewBuilder let search: () -> Search

    @ViewBuilder
    func body(content: Content) -> some View {
        if isWall {
            content
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundHidden()
                .modifier(DarkBars(isActive: true))
                .modifier(BareBarTitle(title: "common.downloads"))
                .modifier(WallButtons(isShown: hasItems) {
                    HStack(spacing: 18) {
                        search()
                        DownloadsSortMenu(sortOrder: $sortOrder)
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                })
        } else {
            content
                .navigationTitle("common.downloads")
                .navigationBarTitleDisplayMode(.large)
                .modifier(SortToolbar(isShown: hasItems, sortOrder: $sortOrder))
        }
    }
}

/// The wall's buttons, left out while there's nothing to search or sort: from iOS 26 an empty item
/// still draws its glass.
private struct WallButtons<Buttons: View>: ViewModifier {
    let isShown: Bool
    @ViewBuilder let buttons: () -> Buttons

    @ViewBuilder
    func body(content: Content) -> some View {
        if isShown {
            content.toolbar { ToolbarItem(placement: .topBarTrailing, content: buttons) }
        } else {
            content
        }
    }
}
#endif

// MARK: - Manga Progress Row (downloading / pending / failed)

private struct MangaDownloadProgressRow: View {
    @State private var errorExpanded = false
    let item: MangaDownloadItem

    var body: some View {
        HStack(spacing: 12) {
            CachedAsyncImage(urlString: item.coverImage)
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.mangaTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(item.chapterName).font(.caption).foregroundStyle(.secondary).lineLimit(1)

                switch item.state {
                case .downloading:
                    HStack(spacing: 8) {
                        ProgressView(value: item.progress).tint(.accentColor)
                        Text("\(Int(item.progress * 100))%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                case .pending:
                    Text("downloads.waiting").font(.caption2).foregroundStyle(.secondary)
                case .failed:
                    HStack {
                        Text(item.error ?? String(localized: "downloads.download_failed"))
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(errorExpanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: errorExpanded)
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.15)) { errorExpanded.toggle() }
                            }
                            .copyErrorContextMenu(item.error)
                        Spacer()
                        Button { MangaDownloadManager.shared.retry(item) } label: {
                            Label("common.retry", icon: "arrow.clockwise")
                                .font(.caption2.bold()).foregroundStyle(AppTint.mark)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(AppTint.mark.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                default:
                    EmptyView()
                }
            }
            Spacer()
            switch item.state {
            case .downloading: ProgressView().controlSize(.small)
            case .pending: IconView("hourglass").foregroundStyle(.secondary)
            case .failed: IconView("exclamationmark.triangle.fill").foregroundStyle(.red)
            default: EmptyView()
            }
        }
    }
}

/// The Downloads sort menu, shown once there's something to sort.
private struct SortToolbar: ViewModifier {
    let isShown: Bool
    @Binding var sortOrder: DownloadsView.SortOrder

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            // Left out, not left empty: from iOS 26 an empty item still draws its glass.
            content.toolbar {
                if isShown {
                    ToolbarItem(placement: .primaryAction) { menu }
                }
            }
        } else {
            // A bare `if` in a toolbar builder needs iOS 16; before it, the condition lives
            // inside the item.
            content.toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if isShown { menu }
                }
            }
        }
    }

    private var menu: some View { DownloadsSortMenu(sortOrder: $sortOrder) }
}

private struct DownloadsSortMenu: View {
    @Binding var sortOrder: DownloadsView.SortOrder

    var body: some View {
        Menu {
            Picker("common.sort_by", selection: $sortOrder) {
                ForEach(DownloadsView.SortOrder.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            IconView("arrow.up.arrow.down")
        }
    }
}

#endif
