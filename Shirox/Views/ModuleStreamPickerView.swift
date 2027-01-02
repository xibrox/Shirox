import Combine
import SwiftUI

// MARK: - VM Store

@MainActor
private final class ModuleStreamVMStore: ObservableObject {
    var viewModels: [String: ModuleStreamRowViewModel] = [:]

    func get(for module: ModuleDefinition, mediaId: Int?, animeTitle: String, episodeNumber: Int,
             seasonNumbering: ModuleSeasonNumbering? = nil,
             seanimeMedia: SeanimeSearchMedia? = nil) -> ModuleStreamRowViewModel {
        if let vm = viewModels[module.id] { return vm }
        let vm = ModuleStreamRowViewModel(module: module, mediaId: mediaId, animeTitle: animeTitle,
                                          targetEpisodeNumber: episodeNumber, seasonNumbering: seasonNumbering,
                                          seanimeMedia: seanimeMedia)
        viewModels[module.id] = vm
        return vm
    }
}

// MARK: - Sheet

struct ModuleStreamPickerView: View {
    let mediaId: Int?
    let animeTitle: String
    let episodeNumber: Int
    /// A Simkl season's numbering. Nil everywhere else, which leaves the picker exactly as it was.
    var seasonNumbering: ModuleSeasonNumbering?
    /// The show, for Seanime streaming providers' searches — from the anime page's AniList entry.
    var seanimeMedia: SeanimeSearchMedia?
    /// The streams are for downloading. Jellyfin's play, so it isn't offered.
    var isDownload = false
    /// Another stream was asked for, so Automatic Matching doesn't pick.
    var picksByHand = false
    let onDismiss: () -> Void
    let onStreamsLoaded: ([StreamResult], StreamResult?, String?, Int?, String?) -> Void  // allStreams, selectedStream, showHref, availableCount, episodeHref

    @EnvironmentObject private var moduleManager: ModuleManager
    @AppStorage("useDefaultExtension") private var useDefaultExtension = false
    @StateObject private var vmStore = ModuleStreamVMStore()
    @StateObject private var jellyfin = JellyfinMatches()
    /// Automatic Matching's state: the module it's looking in, and whether it's over.
    @State private var matching: ModuleDefinition?
    @State private var matchingEnded = false

    private var visibleModules: [ModuleDefinition] {
        if useDefaultExtension, let active = moduleManager.activeModule, active.kind == .anime {
            return [active]
        }
        return moduleManager.episodeSources
    }

    var body: some View {
        NavigationStack {
            Group {
                if modulesToMatch.isEmpty || matchingEnded { rows } else { matchingStatus }
            }
            .navigationTitle(isDownload ? LocalizedStringKey("downloads.download_episode \(episodeNumber)")
                                        : LocalizedStringKey("modules.watch_episode \(episodeNumber)"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { onDismiss() }
                }
            }
            .appTint()
        }
        .task(id: matchingEnded) { await match() }
        .task { if !isDownload { await jellyfin.search(animeTitle) } }
        #if os(iOS)
        .adaptivePresentationDetents([.medium, .large])

        #else

        .macSheetFrame()

        #endif
    }

    private func rowVm(for module: ModuleDefinition) -> ModuleStreamRowViewModel {
        vmStore.get(for: module, mediaId: mediaId, animeTitle: animeTitle, episodeNumber: episodeNumber,
                    seasonNumbering: seasonNumbering, seanimeMedia: seanimeMedia)
    }

    private func finish(with module: ModuleDefinition, _ streams: [StreamResult], _ selected: StreamResult?,
                        _ showHref: String?, _ count: Int?, _ episodeHref: String?) {
        moduleManager.selectModule(module)
        onDismiss()
        onStreamsLoaded(streams, selected, showHref, count, episodeHref)
    }

    // MARK: Automatic Matching

    private var modulesToMatch: [ModuleDefinition] {
        picksByHand ? [] : ModuleAutoMatch.modules(from: moduleManager.episodeSources)
    }

    private func match() async {
        guard !matchingEnded else { return }
        for module in modulesToMatch {
            matching = module
            let vm = rowVm(for: module)
            let streams = await vm.findAutomatically()
            // Cancelled, or choosing by hand since: the rows are looking for themselves.
            guard !Task.isCancelled, !matchingEnded else { return }
            guard let streams, let first = streams.first else {
                vmStore.viewModels[module.id] = nil
                continue
            }
            matchingEnded = true
            let saved = ModuleSearchAliasManager.shared.getLastStreamTitle(moduleId: module.id)
            finish(with: module, streams, streams.first { $0.title == saved } ?? first,
                   vm.selectedEpisodeHref, vm.availableCount, vm.selectedEpisodeActualHref)
            return
        }
        matchingEnded = true
    }

    private var matchingStatus: some View {
        VStack(spacing: 20) {
            ProgressView()
            if let matching {
                Text("modules.looking_in \(matching.sourceName)")
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            Button("modules.choose_myself") {
                // The rows start afresh, and the search going on stops with its task.
                vmStore.viewModels.removeAll()
                matchingEnded = true
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var rows: some View {
        ModulePickerRows {
            if !jellyfin.items.isEmpty {
                JellyfinMatchesShelf(items: jellyfin.items)
                    .listRowInsets(EdgeInsets())
                    .modulePickerRow()
            }
            if visibleModules.isEmpty {
                Text("modules.no_anime_modules")
                    .foregroundStyle(.secondary)
                    .modulePickerRow()
            }
            ForEach(visibleModules) { module in
                ModuleStreamRow(
                    module: module,
                    mediaId: mediaId,
                    animeTitle: animeTitle,
                    episodeNumber: episodeNumber,
                    rowVm: rowVm(for: module)
                ) { streams, selectedStream, showHref, availableCount, episodeHref in
                    finish(with: module, streams, selectedStream, showHref, availableCount, episodeHref)
                }
                .modulePickerRow()
            }
        }
    }
}

// MARK: - Row ViewModel

@MainActor
private final class ModuleStreamRowViewModel: ObservableObject {
    enum State {
        case idle
        case loading
        case searchResults([SearchItem])
        case loadingEpisodes(SearchItem)
        case selectingEpisode([EpisodeLink])
        case loadingStreams
        case notFound
        case error(String)
    }

    @Published var state: State = .idle
    @Published var searchTitle: String
    @Published var readyStreams: [StreamResult]?
    @Published var selectedEpisodeHref: String?  // Show/search-result href (used to re-fetch the episode list)
    @Published var selectedEpisodeActualHref: String?  // The matched episode's own unique href (anchors Next Episode)
    @Published var availableCount: Int?        // Track total episodes in this module result
    @Published var cloudflareURL: URL?         // Set when *this* module's runner hit a Turnstile wall

    /// Captures whether this row's runner hit Cloudflare, then transitions to a settled state.
    private func settle(_ newState: State) {
        cloudflareURL = runner?.lastTurnstileURL
        state = newState
    }

    let module: ModuleDefinition
    let mediaId: Int?
    let originalAnimeTitle: String
    let targetEpisodeNumber: Int
    let seasonNumbering: ModuleSeasonNumbering?
    let seanimeMedia: SeanimeSearchMedia?

    private var runner: ModuleJSRunner?
    private var currentTask: Task<Void, Never>?
    private var currentSearchResultHref: String?  // Track active search result for manual episode selection

    init(module: ModuleDefinition, mediaId: Int?, animeTitle: String, targetEpisodeNumber: Int,
         seasonNumbering: ModuleSeasonNumbering? = nil, seanimeMedia: SeanimeSearchMedia? = nil) {
        self.module = module
        self.mediaId = mediaId
        self.originalAnimeTitle = animeTitle
        self.targetEpisodeNumber = targetEpisodeNumber
        self.seasonNumbering = seasonNumbering
        self.seanimeMedia = seanimeMedia
        
        // Load custom alias if available, otherwise fallback to original title
        if let alias = ModuleSearchAliasManager.shared.getAlias(mediaId: mediaId, animeTitle: animeTitle, moduleId: module.id) {
            self.searchTitle = alias
        } else {
            self.searchTitle = animeTitle
        }
    }

    func cancel() {
        currentTask?.cancel()
        currentTask = nil
        state = .idle
    }

    func cancelIfSearching() {
        switch state {
        case .loading, .loadingEpisodes, .loadingStreams:
            currentTask?.cancel()
            currentTask = nil
            state = .idle
        default:
            break
        }
    }

    func startFind() {
        guard case .idle = state else { return }
        // At once, not when the task gets going: the row showed "Not searching" for a frame.
        state = .loading
        persistSearchTitle()
        let lastUsed = UserDefaults.standard.string(forKey: "lastUsedModuleId")
        let isPreferred = lastUsed != nil ? lastUsed == module.id : ModuleManager.shared.activeModule?.id == module.id
        if UserDefaults.standard.bool(forKey: "autoPickLastSearchResult"),
           isPreferred,
           let savedHref = ModuleSearchAliasManager.shared.getLastSearchResultHref(
               mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id) {
            currentTask = Task { await findFast(savedHref: savedHref) }
        } else {
            currentTask = Task { await find() }
        }
    }

    func startSelectResult(_ item: SearchItem, targetEpisodeNumber: Int) {
        persistSearchTitle()
        ModuleSearchAliasManager.shared.setLastSearchResultHref(
            mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id, href: item.href)
        currentTask = Task { await selectResult(item, targetEpisodeNumber: targetEpisodeNumber) }
    }

    private func persistSearchTitle() {
        ModuleSearchAliasManager.shared.setAlias(
            mediaId: mediaId,
            animeTitle: originalAnimeTitle,
            moduleId: module.id,
            alias: searchTitle
        )
    }

    func startSelectEpisode(_ episode: EpisodeLink) {
        currentTask = Task { await selectEpisode(episode) }
    }

    /// Franchise episodes preceding this AniList season, so a combined-season module list can be
    /// indexed to the right season. 0 for module-only flows (no AniList id) or single-season shows.
    private func seasonOffset() async -> Int {
        guard let mediaId else { return 0 }
        return await SeasonChainMapper.shared.resolveOffset(anchorAniListID: mediaId, anchorMALID: nil) ?? 0
    }

    /// The offset `matchEpisode` looks episodes up by. A Simkl season supplies its own, used only
    /// on a page listing every season; everything else keeps the AniList season chain's.
    private func episodeOffset(listCount: Int) async -> Int {
        if let seasonNumbering { return seasonNumbering.offset(forListCount: listCount) }
        return await seasonOffset()
    }

    // Fast path: skip search entirely, go straight to episodes using the saved href.
    // Falls back to full search if the href no longer works.
    func findFast(savedHref: String) async {
        state = .loading
        readyStreams = nil

        let r = ModuleJSRunner()
        runner = r

        do {
            try await r.load(module: module)
            var episodes = try await r.fetchEpisodes(url: savedHref)
            if episodes.isEmpty {
                try await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { return }
                episodes = try await r.fetchEpisodes(url: savedHref)
            }
            availableCount = episodes.count
            currentSearchResultHref = savedHref

            if let matched = matchEpisode(from: episodes, target: targetEpisodeNumber, seasonOffset: await episodeOffset(listCount: episodes.count)) {
                state = .loadingStreams
                selectedEpisodeHref = savedHref
                selectedEpisodeActualHref = matched.href
                let streams = try await r.fetchStreams(episodeUrl: matched.href)
                if streams.isEmpty {
                    settle(.error(String(localized: "downloads.no_streams_found_for_episode \(targetEpisodeNumber)")))
                } else {
                    readyStreams = streams
                }
            } else {
                // Saved result doesn't contain the target episode (wrong series entry or stale href).
                // Clear the bad saved href and fall back to full search.
                ModuleSearchAliasManager.shared.setLastSearchResultHref(
                    mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id, href: "")
                await find()
            }
        } catch {
            if (error as? CancellationError) != nil { return }
            // Stale href — fall back to full search
            await find()
        }
    }

    /// Automatic Matching: the streams of the episode, when this module surely has the show. The
    /// result picked for it before is used again.
    func findAutomatically() async -> [StreamResult]? {
        state = .loading
        if let saved = ModuleSearchAliasManager.shared.getLastSearchResultHref(
            mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id) {
            await findFast(savedHref: saved)
        } else {
            await find()
        }
        if Task.isCancelled { return nil }
        if case .searchResults(let results) = state {
            let titles = [originalAnimeTitle, searchTitle, seanimeMedia?.englishTitle, seanimeMedia?.romajiTitle].compactMap { $0 }
            guard let pick = ModuleAutoMatch.pick(titles: titles, from: results, title: { $0.title }) else { return nil }
            await selectResult(pick.item, targetEpisodeNumber: targetEpisodeNumber, mustListSeason: pick.needsLaterSeasons)
            if readyStreams != nil {
                ModuleSearchAliasManager.shared.setLastSearchResultHref(
                    mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id, href: pick.item.href)
            }
        }
        return readyStreams
    }

    func find() async {
        let keyword = searchTitle.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { state = .idle; return }

        state = .loading
        readyStreams = nil

        let r = ModuleJSRunner()
        runner = r
        r.seanimeMedia = seanimeMedia

        do {
            try await r.load(module: module)
            var results = try await r.search(keyword: keyword)

            if results.isEmpty {
                // Some modules (e.g. animepahe) need a warm session before search works;
                // retry once automatically before showing "Not Found".
                try await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { return }
                results = try await r.search(keyword: keyword)
            }

            if results.isEmpty {
                settle(.notFound)
            } else {
                // Surface the entry that matches the AniList title's season first, so multi-season
                // shows (separate per-season entries) don't bury the right one behind look-alikes.
                let ordered = SearchResultMatcher.ranked(query: originalAnimeTitle, items: results, title: { $0.title })
                settle(.searchResults(ordered))
            }
        } catch {
            if (error as? CancellationError) != nil { return }
            settle(.error(error.localizedDescription))
        }
    }

    /// `mustListSeason`: the result is an earlier season's, whose page has to go on to this one.
    func selectResult(_ item: SearchItem, targetEpisodeNumber: Int, mustListSeason: Bool = false) async {
        guard let r = runner else { return }
        state = .loadingEpisodes(item)
        currentSearchResultHref = item.href

        do {
            var episodes = try await r.fetchEpisodes(url: item.href)
            if episodes.isEmpty {
                try await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { return }
                episodes = try await r.fetchEpisodes(url: item.href)
            }
            availableCount = episodes.count

            let offset = await episodeOffset(listCount: episodes.count)
            if mustListSeason, offset <= 0 || episodes.count < offset + targetEpisodeNumber {
                settle(.selectingEpisode(episodes))
                return
            }
            if let matched = matchEpisode(from: episodes, target: targetEpisodeNumber, seasonOffset: offset) {
                state = .loadingStreams
                selectedEpisodeHref = item.href
                selectedEpisodeActualHref = matched.href
                let streams = try await r.fetchStreams(episodeUrl: matched.href)
                if streams.isEmpty {
                    settle(.error(String(localized: "downloads.no_streams_found_for_episode \(targetEpisodeNumber)")))
                } else {
                    readyStreams = streams
                }
            } else {
                settle(.selectingEpisode(episodes))
            }
        } catch {
            if (error as? CancellationError) != nil { return }
            settle(.error(error.localizedDescription))
        }
    }

    /// Finds the episode matching `target`, handling modules that use absolute episode
    /// numbering (e.g., Season 2 numbered as episodes 25–48 instead of 1–24).
    ///
    /// `seasonOffset` is the number of franchise episodes preceding this AniList season. When
    /// the module concatenates every season into one list (e.g. AniWorld groups all seasons
    /// under one show, numbering restarts per season), a per-season number like "1" is
    /// ambiguous and the exact match would grab season 1. With a known offset we select by
    /// absolute position instead — but only when the list is actually long enough to contain
    /// that season, so single-season lists fall straight through to the existing logic.
    private func matchEpisode(from episodes: [EpisodeLink], target: Int, seasonOffset: Int = 0) -> EpisodeLink? {
        let targetDouble = Double(target)

        // 0. Combined multi-season list: pick by absolute position.
        if seasonOffset > 0 {
            let absoluteIndex = seasonOffset + target - 1 // 0-based
            if episodes.indices.contains(absoluteIndex) {
                return episodes[absoluteIndex]
            }
        }

        // 1. Exact match
        if let exact = episodes.first(where: { $0.number == targetDouble }) {
            return exact
        }

        // 2. Rounded match — catches modules that label ep 1 as 1.0 but ep 1.5 as a special
        if let rounded = episodes.first(where: { round($0.number) == targetDouble }) {
            return rounded
        }

        // 3. Offset match — module uses absolute numbering (e.g., S2 = eps 25–48).
        //    Only apply when every episode number exceeds the target, meaning the
        //    module doesn't start at 1 for this season.
        if let minEp = episodes.map(\.number).min(), minEp > targetDouble {
            let offsetTarget = minEp + targetDouble - 1
            if let offset = episodes.first(where: { $0.number == offsetTarget }) {
                return offset
            }
        }

        return nil
    }

    func selectEpisode(_ episode: EpisodeLink) async {
        guard let r = runner else { return }
        state = .loadingStreams
        do {
            let streams = try await r.fetchStreams(episodeUrl: episode.href)
            if streams.isEmpty {
                settle(.error(String(localized: "common.no_streams_found")))
            } else {
                // Use the current search result href if available (from manual episode selection)
                if let href = currentSearchResultHref {
                    selectedEpisodeHref = href
                }
                selectedEpisodeActualHref = episode.href
                readyStreams = streams
            }
        } catch {
            if (error as? CancellationError) != nil { return }
            settle(.error(error.localizedDescription))
        }
    }

    func reset() {
        currentTask?.cancel()
        currentTask = nil
        state = .idle
        readyStreams = nil
        runner = nil
        currentSearchResultHref = nil
        cloudflareURL = nil
    }

    /// Runs the user-initiated Cloudflare challenge for this module, then re-runs the search.
    func verifyAndRetry() {
        guard let url = cloudflareURL else { return }
        Task {
            try? await CloudflareBypassManager.shared.triggerBypass(for: url)
            reset()
            startFind()
        }
    }
}

// MARK: - Row View

private struct ModuleStreamRow: View {
    let module: ModuleDefinition
    let mediaId: Int?
    let animeTitle: String
    let episodeNumber: Int
    let onStreamsLoaded: ([StreamResult], StreamResult?, String?, Int?, String?) -> Void

    @ObservedObject var rowVm: ModuleStreamRowViewModel
    @State private var showAllResults = false
    /// The "Show All" button the results sheet grows out of.
    @Namespace private var resultsZoom
    @State private var showStreamPicker = false
    @AppStorage("autoPickLastStream") private var autoPickLastStream = false

    init(
        module: ModuleDefinition,
        mediaId: Int?,
        animeTitle: String,
        episodeNumber: Int,
        rowVm: ModuleStreamRowViewModel,
        onStreamsLoaded: @escaping ([StreamResult], StreamResult?, String?, Int?, String?) -> Void
    ) {
        self.module = module
        self.mediaId = mediaId
        self.animeTitle = animeTitle
        self.episodeNumber = episodeNumber
        self.onStreamsLoaded = onStreamsLoaded
        self._rowVm = ObservedObject(wrappedValue: rowVm)
    }

    private var isPreferredModule: Bool {
        let lastUsed = UserDefaults.standard.string(forKey: "lastUsedModuleId")
        return lastUsed != nil ? lastUsed == module.id : ModuleManager.shared.activeModule?.id == module.id
    }

    private func fireStreamsLoaded(_ streams: [StreamResult], selected: StreamResult?, href: String?, count: Int?, episodeHref: String?) {
        UserDefaults.standard.set(module.id, forKey: "lastUsedModuleId")
        onStreamsLoaded(streams, selected, href, count, episodeHref)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            stateContent
        }
        .padding(.vertical, 6)
        .onAppear {
            rowVm.startFind()
        }
        .onDisappear {
            rowVm.cancelIfSearching()
        }
        .onChangeOf(rowVm.readyStreams) { streams in
            guard let streams else { return }
            
            if streams.count == 1 {
                fireStreamsLoaded(streams, selected: streams[0], href: rowVm.selectedEpisodeHref, count: rowVm.availableCount, episodeHref: rowVm.selectedEpisodeActualHref)
            } else if autoPickLastStream,
               isPreferredModule,
               let savedTitle = ModuleSearchAliasManager.shared.getLastStreamTitle(moduleId: module.id),
               let match = streams.first(where: { $0.title == savedTitle }) {
                fireStreamsLoaded(streams, selected: match, href: rowVm.selectedEpisodeHref, count: rowVm.availableCount, episodeHref: rowVm.selectedEpisodeActualHref)
            } else {
                showStreamPicker = true
            }
        }
        .adaptiveSheet(isPresented: $showStreamPicker) {
            if let streams = rowVm.readyStreams {
                ModuleStreamSelectionView(
                    streams: streams,
                    onSelect: { stream in
                        ModuleSearchAliasManager.shared.setLastStreamTitle(moduleId: module.id, title: stream.title)
                        showStreamPicker = false
                        let allStreams = rowVm.readyStreams ?? [stream]
                        fireStreamsLoaded(allStreams, selected: stream, href: rowVm.selectedEpisodeHref, count: rowVm.availableCount, episodeHref: rowVm.selectedEpisodeActualHref)
                    },
                    onDismiss: {
                        showStreamPicker = false
                        rowVm.reset()
                    }
                )
            }
        }
        .adaptiveSheet(isPresented: $showAllResults) {
            if case .searchResults(let items) = rowVm.state {
                SearchResultsPickerSheet(items: items, module: module) { item in
                    showAllResults = false
                    rowVm.startSelectResult(item, targetEpisodeNumber: episodeNumber)
                }
                .zoomingOut(of: "allResults", in: resultsZoom)
            }
        }
    }

    // MARK: Header

    private var headerRow: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: module.iconUrl ?? "")) { phase in
                if case .success(let img) = phase {
                    img.resizable().scaledToFill()
                } else {
                    IconView("puzzlepiece.extension")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                Text(module.sourceName)
                    .font(.subheadline).fontWeight(.semibold)
                if let lang = module.language {
                    Text(lang.uppercased())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
            actionButton
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch rowVm.state {
        case .idle:
            Button("common.find") { rowVm.startFind() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .foregroundStyle(.primary)

        case .loading, .loadingEpisodes, .loadingStreams:
            Button { rowVm.cancel() } label: {
                IconView("xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

        case .searchResults, .selectingEpisode, .notFound, .error:
            Button("common.retry") { rowVm.reset(); rowVm.startFind() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .foregroundStyle(.primary)
        }
    }

    // MARK: State content

    /// Every state fills the same search field, status line and strip, so the row keeps its
    /// height from searching to results, nothing found or an error.
    private var stateContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                titleField
                if case .searchResults = rowVm.state {
                    Button("downloads.show_all") { showAllResults = true }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .zoomSource("allResults", in: resultsZoom, cornerRadius: 8)
                }
            }
            ModulePickerStatusLine(text: statusText, isWorking: isWorking, accessory: statusAccessory)
            strip
        }
    }

    private var isWorking: Bool {
        switch rowVm.state {
        case .loading, .loadingEpisodes, .loadingStreams: return true
        default: return false
        }
    }

    private var statusText: String {
        switch rowVm.state {
        case .idle: return String(localized: "downloads.search_stopped")
        case .loading: return String(localized: "downloads.searching \(rowVm.searchTitle)")
        case .loadingEpisodes(let item): return String(localized: "downloads.loading_episodes_for \(item.title)")
        case .loadingStreams: return String(localized: "common.fetching_streams")
        case .searchResults(let items): return String(localized: "downloads.results \(items.count)")
        case .selectingEpisode: return String(localized: "downloads.episode_wasnt_matched_pick_it \(episodeNumber)")
        case .notFound: return rowVm.cloudflareURL != nil ? String(localized: "downloads.blocked_by_cloudflare") : String(localized: "common.no_results")
        case .error: return rowVm.cloudflareURL != nil ? String(localized: "downloads.blocked_by_cloudflare") : String(localized: "common.couldnt_load")
        }
    }

    /// The verify button beside results, which a blocked poster can still need.
    private var statusAccessory: AnyView? {
        switch rowVm.state {
        case .searchResults, .selectingEpisode:
            guard rowVm.cloudflareURL != nil else { return nil }
            return AnyView(CloudflareVerifyCompactButton { rowVm.verifyAndRetry() })
        default:
            return nil
        }
    }

    @ViewBuilder
    private var strip: some View {
        switch rowVm.state {
        case .idle:
            ModulePickerMessage(icon: "magnifyingglass", title: String(localized: "downloads.not_searching"),
                                detail: String(localized: "downloads.tap_find_to_search_this"))

        case .loading, .loadingEpisodes, .loadingStreams:
            ModulePickerSkeletonStrip()

        case .searchResults(let items):
            ModulePickerStrip {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(items) { item in
                            Button {
                                rowVm.startSelectResult(item, targetEpisodeNumber: episodeNumber)
                            } label: {
                                SearchResultCard(item: item)
                            }
                            .buttonStyle(.plain)
                            .fullTitleContextMenu(item.title)
                        }
                    }
                    .padding(.bottom, 2)
                }
            }

        case .selectingEpisode(let episodes):
            ModulePickerEpisodeGrid(episodes: episodes) { rowVm.startSelectEpisode($0) }

        case .notFound:
            if rowVm.cloudflareURL != nil {
                ModulePickerMessage(icon: "shield.lefthalf.filled", title: String(localized: "downloads.blocked_by_cloudflare"),
                                    tint: .orange) {
                    CloudflareVerifyInlineButton { rowVm.verifyAndRetry() }
                }
            } else {
                ModulePickerMessage(icon: "questionmark.square.dashed", title: String(localized: "downloads.nothing_found"),
                                    detail: String(localized: "downloads.try_another_title_in_the"))
            }

        case .error(let msg):
            if rowVm.cloudflareURL != nil {
                // The module's real failure is the site's browser check, whatever it reported.
                ModulePickerMessage(icon: "shield.lefthalf.filled", title: String(localized: "downloads.blocked_by_cloudflare"),
                                    detail: String(localized: "modules.the_site_asked_for_a"),
                                    tint: .orange) {
                    CloudflareVerifyInlineButton { rowVm.verifyAndRetry() }
                }
            } else {
                ModulePickerMessage(icon: "exclamationmark.triangle", title: String(localized: "common.couldnt_load"),
                                    detail: msg, tint: .orange)
            }
        }
    }

    private var titleField: some View {
        HStack(spacing: 6) {
            IconView("magnifyingglass")
                .font(.caption).foregroundStyle(.secondary)
            TextField("downloads.search_title", text: $rowVm.searchTitle)
                // The rounded fill around it is its border.
                .textFieldStyle(.plain)
                .font(.caption)
                .onSubmit { rowVm.reset(); rowVm.startFind() }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Compact search result card

private struct SearchResultCard: View {
    let item: SearchItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: 72)
                .overlay(
                    ZStack {
                        CachedAsyncImage(urlString: item.image)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.5),
                                .init(color: .black.opacity(0.8), location: 1)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 2)

            CardTitle(item.title)
                .font(.caption2.weight(.medium))
                .frame(width: 72, height: 32, alignment: .topLeading)
                .foregroundStyle(.primary)
        }
        .frame(width: 72)
        .contentShape(Rectangle())
    }
}

// MARK: - Full results picker sheet

private struct SearchResultsPickerSheet: View {
    let items: [SearchItem]
    let module: ModuleDefinition
    let onSelect: (SearchItem) -> Void

    private let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(items) { item in
                        Button { onSelect(item) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Color.clear
                                    .aspectRatio(2 / 3, contentMode: .fit)
                                    .overlay(
                                        ZStack {
                                            CachedAsyncImage(urlString: item.image)
                                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                                .clipped()
                                            LinearGradient(
                                                stops: [
                                                    .init(color: .clear, location: 0.5),
                                                    .init(color: .black.opacity(0.85), location: 1)
                                                ],
                                                startPoint: .top, endPoint: .bottom
                                            )
                                        }
                                    )
                                    .overlay(alignment: .bottomLeading) {
                                        CardTitle(item.title)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 8)
                                            .padding(.bottom, 8)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .shadow(color: .black.opacity(0.3), radius: 5, x: 0, y: 3)
                            }
                        }
                        .buttonStyle(.plain)
                        .fullTitleContextMenu(item.title)
                    }
                }
                .padding(16)
            }
            .softScrollEdges()
            .navigationTitle(module.sourceName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(iOS)
        .adaptivePresentationDetents([.medium, .large])

        #else

        .macSheetFrame()

        #endif
    }
}

// MARK: - Stream Selection View

private struct ModuleStreamSelectionView: View {
    let streams: [StreamResult]
    let onSelect: (StreamResult) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if streams.isEmpty {
                    ContentUnavailableView(
                        "common.no_streams_found",
                        systemImage: "antenna.radiowaves.left.and.right.slash",
                        description: Text("modules.could_not_find_any_playable")
                    )
                } else {
                    List(streams, id: \.url) { stream in
                        Button {
                            onSelect(stream)
                        } label: {
                            HStack(spacing: 12) {
                                IconView("play.circle.fill")
                                    .font(.system(size: 32))
                                    .foregroundStyle(.primary)
                                StreamRowText(stream: stream)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                    .softScrollEdges()
                    #if os(iOS)
                    .listStyle(.insetGrouped)
                    #elseif !os(tvOS)
                    .listStyle(.inset)
                    #endif
                }
            }
            .navigationTitle("modules.select_stream")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel", action: onDismiss)
                }
            }
        }
        #if os(iOS)
        .adaptivePresentationDetents([.medium, .large])

        #else

        .macSheetFrame()

        #endif
    }
}
