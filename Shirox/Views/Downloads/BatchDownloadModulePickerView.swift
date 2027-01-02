#if !os(tvOS)
import SwiftUI

// MARK: - Sheet

struct BatchDownloadModulePickerView: View {
    let mediaId: Int?
    let animeTitle: String
    let episodeNumbers: [Int]
    let imageUrl: String
    /// How a module's list lines up with the season the numbers count in, for a Simkl season.
    var seasonNumbering: ModuleSeasonNumbering?
    let onDismiss: () -> Void

    @EnvironmentObject private var moduleManager: ModuleManager
    @AppStorage("useDefaultExtension") private var useDefaultExtension = false
    @AppStorage("autoPickLastStream") private var autoPickLastStream = false
    @State private var streamPickerItem: StreamPickerItem?
    @State private var chosenStreamTitle: String?
    @State private var chosenPickerItem: StreamPickerItem?

    struct StreamPickerItem: Identifiable {
        let id = UUID()
        let streams: [StreamResult]
        let searchItem: SearchItem
        let module: ModuleDefinition
    }

    private var visibleModules: [ModuleDefinition] {
        if useDefaultExtension, let active = moduleManager.activeModule, active.kind == .anime { return [active] }
        return moduleManager.episodeSources
    }

    private func download(_ pickerItem: StreamPickerItem, streamTitle: String) {
        let mod = pickerItem.module
        let item = pickerItem.searchItem
        let epNums = episodeNumbers
        let imgUrl = imageUrl
        let mId = mediaId
        let mTitle = animeTitle
        let numbering = seasonNumbering
        
        // Fetch episodes once to get the EpisodeLink objects
        Task {
            let r = ModuleJSRunner()
            do {
                try await r.load(module: mod)
                let list = try await r.fetchEpisodes(url: item.href)
                let allEpisodes = numbering?.seasonEpisodes(in: list) ?? list
                // The batch reads each episode's streams through the module in use, which
                // may not be the one picked here.
                _ = await ModuleManager.shared.selectAndAwaitReady(mod)

                DownloadManager.shared.batchDownload(
                    mediaTitle: mTitle,
                    imageUrl: imgUrl,
                    aniListID: mId,
                    moduleId: mod.id,
                    detailHref: item.href,
                    episodes: allEpisodes,
                    episodeNumbers: epNums,
                    streamTitle: streamTitle
                )
            } catch {
                ToastManager.shared.show(message: String(localized: "downloads.failed_to_load_episodes \(error.localizedDescription)"), type: .error)
            }
        }
        onDismiss()
    }

    var body: some View {
        NavigationStack {
            ModulePickerRows {
                ForEach(visibleModules) { module in
                    BatchDownloadModuleRow(
                        module: module,
                        mediaId: mediaId,
                        animeTitle: animeTitle,
                        episodeNumbers: episodeNumbers,
                        imageUrl: imageUrl,
                        seasonNumbering: seasonNumbering
                    ) { streams, searchItem in
                        let found = StreamPickerItem(streams: streams, searchItem: searchItem, module: module)
                        let saved = autoPickLastStream ? ModuleSearchAliasManager.shared.getLastStreamTitle(moduleId: module.id) : nil
                        if streams.count == 1 {
                            download(found, streamTitle: streams[0].title)
                        } else if let match = streams.first(where: { $0.title == saved }) {
                            download(found, streamTitle: match.title)
                        } else {
                            streamPickerItem = found
                        }
                    }
                    .modulePickerRow()
                }
            }
            .navigationTitle("downloads.download_episodes \(episodeNumbers.count)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.done") { onDismiss() }
                }
            }
            .adaptiveSheet(item: $streamPickerItem, onDismiss: {
                guard let streamTitle = chosenStreamTitle, let pickerItem = chosenPickerItem else { return }
                chosenStreamTitle = nil
                chosenPickerItem = nil
                ModuleSearchAliasManager.shared.setLastStreamTitle(moduleId: pickerItem.module.id, title: streamTitle)
                download(pickerItem, streamTitle: streamTitle)
            }, content: { pickerItem in
                DownloadStreamPickerView(streams: pickerItem.streams) { stream in
                    chosenStreamTitle = stream.title
                    chosenPickerItem = pickerItem
                    streamPickerItem = nil
                }
            })
        }
        #if os(iOS)
        .adaptivePresentationDetents([.medium, .large])

        #else

        .macSheetFrame()

        #endif
    }
}

// MARK: - Row ViewModel

@MainActor
private final class BatchDownloadModuleRowViewModel: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case searchResults([SearchItem])
        case downloading(current: Int, total: Int)
        case done(count: Int)
        case notFound
        case error(String)

        static func == (lhs: State, rhs: State) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.loading, .loading), (.notFound, .notFound): return true
            case (.searchResults(let a), .searchResults(let b)): return a.map(\.href) == b.map(\.href)
            case (.downloading(let a, let b), .downloading(let c, let d)): return a == c && b == d
            case (.done(let a), .done(let b)): return a == b
            case (.error(let a), .error(let b)): return a == b
            default: return false
            }
        }
    }

    @Published var state: State = .idle
    @Published var searchTitle: String
    @Published var readyStreams: [StreamResult]?
    @Published var readySearchItem: SearchItem?
    @Published var cloudflareURL: URL?

    private func settle(_ newState: State) {
        cloudflareURL = runner?.lastTurnstileURL
        state = newState
    }

    let module: ModuleDefinition
    let mediaId: Int?
    let episodeNumbers: [Int]
    let imageUrl: String
    let seasonNumbering: ModuleSeasonNumbering?
    private let originalAnimeTitle: String

    private var runner: ModuleJSRunner?
    private var currentTask: Task<Void, Never>?

    init(module: ModuleDefinition, mediaId: Int?, animeTitle: String, episodeNumbers: [Int], imageUrl: String, seasonNumbering: ModuleSeasonNumbering?) {
        self.module = module
        self.seasonNumbering = seasonNumbering
        self.mediaId = mediaId
        self.episodeNumbers = episodeNumbers
        self.imageUrl = imageUrl
        self.originalAnimeTitle = animeTitle
        self.searchTitle = ModuleSearchAliasManager.shared.getAlias(mediaId: mediaId, animeTitle: animeTitle, moduleId: module.id) ?? animeTitle
    }

    func cancel() { currentTask?.cancel(); currentTask = nil; state = .idle }

    func startFind() {
        state = .loading   // at once, or the row shows String(localized: "downloads.not_searching") for a frame
        ModuleSearchAliasManager.shared.setAlias(mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id, alias: searchTitle)
        if UserDefaults.standard.bool(forKey: "autoPickLastSearchResult"),
           let saved = ModuleSearchAliasManager.shared.getLastSearchResultHref(
               mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id) {
            currentTask = Task { await findFast(savedHref: saved) }
        } else {
            currentTask = Task { await find() }
        }
    }

    /// The result picked last time, without a search; a search when it has gone.
    private func findFast(savedHref: String) async {
        let r = ModuleJSRunner(); runner = r
        do {
            try await r.load(module: module)
        } catch {
            if (error as? CancellationError) != nil { return }
            settle(.error(error.localizedDescription))
            return
        }
        await fetchStreamsForPicker(from: SearchItem(title: originalAnimeTitle, image: imageUrl, href: savedHref))
        if case .error = state { await find() }
    }

    func verifyAndRetry() {
        guard let url = cloudflareURL else { return }
        Task {
            try? await CloudflareBypassManager.shared.triggerBypass(for: url)
            reset()
            startFind()
        }
    }

    func startFetchStreamsForPicker(from item: SearchItem) {
        ModuleSearchAliasManager.shared.setLastSearchResultHref(
            mediaId: mediaId, animeTitle: originalAnimeTitle, moduleId: module.id, href: item.href)
        currentTask = Task { await fetchStreamsForPicker(from: item) }
    }

    func reset() { currentTask?.cancel(); currentTask = nil; state = .idle; readyStreams = nil; readySearchItem = nil; runner = nil; cloudflareURL = nil }

    private func find() async {
        let keyword = searchTitle.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { state = .idle; return }
        state = .loading; readyStreams = nil; readySearchItem = nil
        let r = ModuleJSRunner(); runner = r
        do {
            try await r.load(module: module)
            let results = try await r.search(keyword: keyword)
            settle(results.isEmpty ? .notFound : .searchResults(results))
        } catch {
            if (error as? CancellationError) != nil { return }
            settle(.error(error.localizedDescription))
        }
    }

    private func fetchStreamsForPicker(from item: SearchItem) async {
        guard let r = runner else { return }
        state = .loading
        do {
            let list = try await r.fetchEpisodes(url: item.href)
            let allEpisodes = seasonNumbering?.seasonEpisodes(in: list) ?? list
            guard let firstEpNum = episodeNumbers.first,
                  let matched = allEpisodes.first(where: { $0.number == Double(firstEpNum) }) else {
                settle(.error(String(localized: "downloads.could_not_find_episode \(episodeNumbers.first ?? 0)")))
                return
            }
            let streams = try await r.fetchStreams(episodeUrl: matched.href)
            if streams.isEmpty {
                settle(.error(String(localized: "common.no_streams_found")))
            } else {
                readyStreams = streams
                readySearchItem = item
            }
        } catch {
            if (error as? CancellationError) != nil { return }
            settle(.error(error.localizedDescription))
        }
    }
}

// MARK: - Row View

private struct BatchDownloadModuleRow: View {
    let module: ModuleDefinition
    let mediaId: Int?
    let animeTitle: String
    let episodeNumbers: [Int]
    let imageUrl: String
    let onStreamsForPicker: ([StreamResult], SearchItem) -> Void

    @StateObject private var rowVm: BatchDownloadModuleRowViewModel
    @State private var showAllResults = false
    /// The "Show All" button the results sheet grows out of.
    @Namespace private var resultsZoom

    init(module: ModuleDefinition, mediaId: Int?, animeTitle: String, episodeNumbers: [Int], imageUrl: String,
         seasonNumbering: ModuleSeasonNumbering?,
         onStreamsForPicker: @escaping ([StreamResult], SearchItem) -> Void) {
        self.module = module
        self.mediaId = mediaId
        self.animeTitle = animeTitle
        self.episodeNumbers = episodeNumbers
        self.imageUrl = imageUrl
        self.onStreamsForPicker = onStreamsForPicker
        _rowVm = StateObject(wrappedValue: BatchDownloadModuleRowViewModel(
            module: module, mediaId: mediaId, animeTitle: animeTitle,
            episodeNumbers: episodeNumbers, imageUrl: imageUrl, seasonNumbering: seasonNumbering
        ))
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
        .onChangeOf(rowVm.readyStreams) { streams in
            guard let streams, let item = rowVm.readySearchItem else { return }
            onStreamsForPicker(streams, item)
        }
        .adaptiveSheet(isPresented: $showAllResults) {
            if case .searchResults(let items) = rowVm.state {
                BatchSearchResultsPickerSheet(items: items, module: module, episodeCount: episodeNumbers.count) { item in
                    showAllResults = false
                    rowVm.startFetchStreamsForPicker(from: item)
                }
                .zoomingOut(of: "allResults", in: resultsZoom)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: module.iconUrl ?? "")) { phase in
                if case .success(let img) = phase {
                    img.resizable().scaledToFill()
                } else {
                    IconView("puzzlepiece.extension").foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                Text(module.sourceName).font(.subheadline).fontWeight(.semibold)
                if let lang = module.language {
                    Text(lang.uppercased()).font(.caption2).foregroundStyle(.secondary)
                }
            }

            Spacer()
            actionButton
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch rowVm.state {
        case .idle, .notFound, .error:
            Button("common.find") { rowVm.startFind() }
                .buttonStyle(.bordered).controlSize(.small)
        case .loading, .downloading:
            Button { rowVm.cancel() } label: {
                IconView("xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        case .searchResults:
            Button("common.retry") { rowVm.reset(); rowVm.startFind() }
                .buttonStyle(.bordered).controlSize(.small).foregroundStyle(Color.accentColor)
        case .done:
            IconView("checkmark.circle.fill").foregroundStyle(.green).font(.title3)
        }
    }

    /// Every state fills the same search field, status line and strip, so the row keeps its
    /// height from searching to results, nothing found or an error.
    private var stateContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                titleField
                if case .searchResults = rowVm.state {
                    Button("downloads.show_all") { showAllResults = true }
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                        .zoomSource("allResults", in: resultsZoom, cornerRadius: 8)
                }
            }
            ModulePickerStatusLine(text: statusText, isWorking: isWorking, accessory: statusAccessory)
            strip
        }
    }

    private var isWorking: Bool {
        switch rowVm.state {
        case .loading, .downloading: return true
        default: return false
        }
    }

    private var statusText: String {
        switch rowVm.state {
        case .idle: return String(localized: "downloads.search_stopped")
        case .loading: return String(localized: "downloads.searching \(rowVm.searchTitle)")
        case .searchResults(let items): return String(localized: "downloads.results \(items.count)")
        case .downloading(let current, let total): return String(localized: "downloads.fetching_of \(current) \(total)")
        case .done: return String(localized: "downloads.queued")
        case .notFound: return rowVm.cloudflareURL != nil ? String(localized: "downloads.blocked_by_cloudflare") : String(localized: "common.no_results")
        case .error: return String(localized: "common.couldnt_load")
        }
    }

    private var statusAccessory: AnyView? {
        guard case .searchResults = rowVm.state, rowVm.cloudflareURL != nil else { return nil }
        return AnyView(CloudflareVerifyCompactButton { rowVm.verifyAndRetry() })
    }

    @ViewBuilder
    private var strip: some View {
        switch rowVm.state {
        case .idle:
            ModulePickerMessage(icon: "magnifyingglass", title: String(localized: "downloads.not_searching"),
                                detail: String(localized: "downloads.tap_find_to_search_this"))
        case .loading:
            ModulePickerSkeletonStrip()
        case .searchResults(let items):
            ModulePickerStrip {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(items) { item in
                            Button { rowVm.startFetchStreamsForPicker(from: item) } label: {
                                BatchSearchResultCard(item: item, episodeCount: episodeNumbers.count)
                            }
                            .buttonStyle(.plain)
                            .fullTitleContextMenu(item.title)
                        }
                    }
                    .padding(.bottom, 2)
                }
            }
        case .downloading(let current, let total):
            ModulePickerMessage(icon: "arrow.down.circle", title: String(localized: "downloads.fetching_of_short \(current) \(total)")) {
                ProgressView(value: Double(current), total: Double(max(total, 1)))
                    .frame(maxWidth: 200)
            }
        case .done(let count):
            ModulePickerMessage(icon: "checkmark.circle.fill",
                                title: String(localized: "downloads.queued_episodes \(count)"),
                                detail: String(localized: "downloads.theyre_downloading_now"), tint: .green)
        case .notFound:
            if rowVm.cloudflareURL != nil {
                ModulePickerMessage(icon: "shield.lefthalf.filled", title: String(localized: "downloads.blocked_by_cloudflare"), tint: .orange) {
                    CloudflareVerifyInlineButton { rowVm.verifyAndRetry() }
                }
            } else {
                ModulePickerMessage(icon: "questionmark.square.dashed", title: String(localized: "downloads.nothing_found"),
                                    detail: String(localized: "downloads.try_another_title_in_the"))
            }
        case .error(let msg):
            ModulePickerMessage(icon: "exclamationmark.triangle", title: String(localized: "common.couldnt_load"), detail: msg, tint: .orange) {
                if rowVm.cloudflareURL != nil {
                    CloudflareVerifyInlineButton { rowVm.verifyAndRetry() }
                }
            }
        }
    }

    private var titleField: some View {
        HStack(spacing: 6) {
            IconView("magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField("downloads.search_title", text: $rowVm.searchTitle)
                // The rounded fill around it is its border.
                .textFieldStyle(.plain)
                .font(.caption)
                .onSubmit { rowVm.reset(); rowVm.startFind() }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Search result card

private struct BatchSearchResultCard: View {
    let item: SearchItem
    let episodeCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit).frame(width: 72)
                .overlay(
                    ZStack {
                        CachedAsyncImage(urlString: item.image).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                        LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black.opacity(0.8), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                Text("downloads.eps \(episodeCount)")
                                    .font(.system(size: 8, weight: .bold))
                                    .padding(.horizontal, 4).padding(.vertical, 2)
                                    .foregroundStyle(Color.primary)
                                    .colorInvert()
                                    .background(Color.primary, in: Capsule())
                                    .padding(4)
                            }
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            CardTitle(item.title).font(.caption2.weight(.medium))
                .frame(width: 72, height: 32, alignment: .topLeading).foregroundStyle(.primary)
        }
        .frame(width: 72)
    }
}

// MARK: - Full results picker sheet

private struct BatchSearchResultsPickerSheet: View {
    let items: [SearchItem]
    let module: ModuleDefinition
    let episodeCount: Int
    let onSelect: (SearchItem) -> Void
    private let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(items) { item in
                        Button { onSelect(item) } label: {
                            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                                .overlay(
                                    ZStack {
                                        CachedAsyncImage(urlString: item.image).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                                        LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black.opacity(0.85), location: 1)],
                                                       startPoint: .top, endPoint: .bottom)
                                    }
                                )
                                .overlay(alignment: .bottomLeading) {
                                    CardTitle(item.title).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 8).padding(.bottom, 8)
                                }
                                .overlay(alignment: .topTrailing) {
                                    Text("downloads.eps \(episodeCount)")
                                        .font(.system(size: 8, weight: .bold))
                                        .padding(.horizontal, 6).padding(.vertical, 3)
                                        .foregroundStyle(Color.primary)
                                        .colorInvert()
                                        .background(Color.primary, in: Capsule())
                                        .padding(6)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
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
#endif
