import Combine
import SwiftUI
import UniformTypeIdentifiers

struct SearchView: View {
    #if os(macOS)
    /// The window toolbar's field, when the page is brought up by it rather than having its own.
    var toolbarSearch: MacToolbarSearch?
    #endif
    @StateObject private var vm = SearchViewModel()
    @StateObject private var history = SearchHistoryManager()
    @EnvironmentObject private var moduleManager: ModuleManager
    @ObservedObject private var providerManager = ProviderManager.shared
    @ObservedObject private var discovery = DiscoverySource.shared
    @State private var showModuleList = false
    /// The module button the module list grows out of.
    @Namespace private var moduleListZoom
    @AppStorage(ProviderMenuStyle.key) private var buttonStyle = ProviderMenuStyle.iconAndName
    @AppStorage(SearchViewModel.searchesTrackerKey) private var searchesTracker = false
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isLandscape = false
    // A SINGLE file importer drives both phases. Two `.fileImporter` modifiers in one view
    // tree collide in SwiftUI (only one ever presents, regardless of separate background
    // views), so we switch `allowedContentTypes` by phase instead.
    @State private var showFileImporter = false
    @State private var importPhase: LocalImportPhase = .video
    @State private var pendingSubtitle: SubtitleTrack?
    @State private var addSubtitleUpFront = false
    // When a subtitle is wanted, the video is picked first and staged (copied) here; it only
    // plays once a subtitle is chosen or explicitly skipped.
    @State private var pendingVideoURL: URL?
    @State private var pendingVideoTitle: String?

    private var isLocalModule: Bool { moduleManager.activeModule?.isLocalPlayback == true }

    private var usesToolbarSearch: Bool {
        #if os(macOS)
        toolbarSearch != nil
        #else
        false
        #endif
    }
    /// What the Jellyfin server has of the title searched for, whichever source is in use.
    @StateObject private var jellyfin = JellyfinMatches()
    private var isJellyfinModule: Bool { moduleManager.activeModule?.isJellyfin == true }

    private var platformBackground: Color {
        #if os(iOS)
        Color(UIColor.systemBackground)
        #elseif os(tvOS)
        Color.clear
        #else
        Color(NSColor.windowBackgroundColor)
        #endif
    }

    private var columnCount: Int {
        #if os(iOS)
        guard sizeClass == .regular else { return 2 }
        return isLandscape ? 5 : 4
        #else
        return 4
        #endif
    }

    private var columns: [GridItem] {
        #if os(macOS)
        PosterGrid.columns
        #else
        Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
        #endif
    }

    /// Search a module's site. With "Search with the Tracker" on, an anime module only streams, and
    /// search and its filters stay the tracker's (requested).
    private var usingModule: Bool {
        guard let module = moduleManager.activeModule else { return false }
        return !searchesTracker || module.hasChapters
    }
    private var primaryProvider: ProviderType { providerManager.orderedProviders.first?.providerType ?? .anilist }
    /// What Search draws on without a module: Simkl when chosen, else the chain's first.
    private var shownProvider: ProviderType { discovery.usesSimkl ? .simkl : primaryProvider }

    var body: some View {
        NavigationStack {
            withModuleButton(
                mainContent
                    .fullScreenGrid(imageURL: resultImageURL)
                    .task(id: vm.hasSearched && moduleManager.activeModule?.hasChapters != true ? vm.query : "") {
                        await jellyfin.search(vm.hasSearched && moduleManager.activeModule?.hasChapters != true ? vm.query : "")
                    }
                    .background(SearchActivationObserver { vm.clearResults() })
                    .navigationTitle("common.search")
            )
                .modifier(ConditionalSearchable(enabled: !isLocalModule && !isJellyfinModule && !usesToolbarSearch,
                                                text: $vm.query))
                #if os(macOS)
                .onReceive(toolbarSearch?.$text.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { text in
                    if vm.query != text { vm.query = text }
                }
                .onReceive(toolbarSearch?.$submissions.dropFirst().eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in
                    history.add(vm.query)
                    vm.search(usingModule: usingModule)
                }
                // A history entry or suggestion picked on the page goes into the field.
                .onChangeOf(vm.query) { query in
                    if let toolbarSearch, toolbarSearch.text != query { toolbarSearch.text = query }
                }
                #endif
                // The module button stays up while searching, keyboard and all, rather than
                // going with the navigation bar.
                .keepsToolbarWhileSearching()
                .onSubmit(of: .search) {
                    history.add(vm.query)
                    vm.search(usingModule: usingModule)
                }
                .onChangeOf(vm.query) { new in
                    if new.isEmpty {
                        vm.clearResults()
                    } else if (vm.hasResults || vm.hasSearched) && !vm.isLoading {
                        vm.clearResults()
                    }
                }
                .onChangeOf(moduleManager.moduleReadyId) { newId in
                    guard !vm.query.isEmpty, newId != nil, usingModule else { return }
                    vm.search(usingModule: true)
                }
                .onChangeOf(moduleManager.activeModule) { newModule in
                    guard !vm.query.isEmpty, newModule == nil else { return }
                    vm.search(usingModule: false)
                }
                .onChangeOf(providerManager.orderedProviders.first?.providerType) {
                    guard !vm.query.isEmpty, !usingModule else { return }
                    vm.search(usingModule: false)
                }
                .onChangeOf(discovery.usesSimkl) {
                    guard !vm.query.isEmpty, !usingModule else { return }
                    vm.search(usingModule: false)
                }
        }
        .adaptiveSheet(isPresented: $showModuleList) {
            NavigationStack {
                ModuleListView(showsDone: true)
            }
            .environmentObject(moduleManager)
            .appTint()
            // A List in a Mac sheet has no size of its own: the sheet showed only its toolbar.
            .macSheetFrame()
            .zoomingOut(of: "moduleList", in: moduleListZoom, fromToolbar: true)
        }
        #if os(iOS)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { isLandscape = geo.size.width > geo.size.height }
                    .onChangeOf(geo.size) { size in isLandscape = size.width > size.height }
            }
        )
        #endif
        .onAppear {
            #if os(iOS)
            PlayerPresenter.shared.resetToAppOrientation()
            #endif
        }
    }

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: sizeClass)
    }

    /// The first result's poster, for the page's background.
    private var resultImageURL: String {
        vm.aniListResults.first?.coverImage.thumb
            ?? vm.moduleResults.first?.image
            ?? vm.simklSections.first.flatMap { section in
                section.items.lazy.compactMap { SimklSearch.cardMedia($0, kind: section.kind) }.first
            }?.coverImage.thumb
            ?? ""
    }

    // MARK: - Main Content
    @ViewBuilder
    private var mainContent: some View {
        if isJellyfinModule {
            JellyfinEntryView()
        } else if isLocalModule {
            localEntryView
        } else if !vm.hasResults && !vm.isLoading && !vm.hasSearched {
            if vm.query.isEmpty && moduleManager.activeModule?.hasChapters != true {
                // Nothing typed yet: give people somewhere to go, with any recent searches
                // carried along at the top. Recents used to be a full-height list of their own,
                // which meant one previous search hid browsing entirely.
                if discovery.usesSimkl {
                    SimklBrowseView(
                        columns: columns,
                        recentSearches: history.queries,
                        onSelectRecent: { query in
                            vm.query = query
                            history.add(query)
                            vm.search(usingModule: usingModule)
                        },
                        onDeleteRecent: { history.remove($0) },
                        onClearRecents: { history.clear() }
                    )
                } else {
                    SearchBrowseView(
                        columns: columns,
                        recentSearches: history.queries,
                        onSelectRecent: { query in
                            vm.query = query
                            history.add(query)
                            vm.search(usingModule: usingModule)
                        },
                        onDeleteRecent: { history.remove($0) },
                        onClearRecents: { history.clear() }
                    )
                }
            } else if vm.query.isEmpty && !history.queries.isEmpty {
                // The browse grid is all anime, so a manga module keeps recents on their own screen.
                if usesFullScreen { historyView.hideScrollContentBackground() } else { historyView }
            } else {
                emptyStateView(
                    icon: usingModule ? "puzzlepiece.extension" : "magnifyingglass",
                    title: usingModule ? String(localized: "search.search_via_module") : (discovery.usesSimkl ? String(localized: "search.search_simkl") : String(localized: "search.search_anime_title")),
                    subtitle: usingModule
                        ? String(localized: "search.searching_module \(moduleManager.activeModule?.sourceName ?? String())")
                        : discovery.usesSimkl
                            ? String(localized: "search.find_anime_shows_and_movies")
                            : String(localized: "search.find_any_anime_via \(primaryProvider.displayName)")
                )
            }
        } else if vm.isLoading {
            // The server's matches don't wait for a slow source, nor go when one fails.
            VStack(spacing: 0) {
                jellyfinShelf
                loadingView
            }
        } else if let err = vm.errorMessage {
            VStack(spacing: 0) {
                jellyfinShelf
                emptyStateView(
                    icon: "exclamationmark.triangle",
                    title: String(localized: "search.something_went_wrong"),
                    subtitle: err
                )
            }
        } else if !vm.hasResults && !vm.query.isEmpty {
            VStack(spacing: 0) {
                jellyfinShelf
                ContentUnavailableView.search(text: vm.query)
                    .frame(maxHeight: .infinity)
            }
        } else if !vm.simklSections.isEmpty {
            simklResultsView
        } else {
            resultsView
        }
    }

    // MARK: - Local Playback Entry

    /// The video is always chosen first. While "Add subtitle file" is on, the first pick stages
    /// the video and the second pick is the subtitle; otherwise the video plays immediately.
    /// Driving the button label off this makes each step explicit, so the user always knows
    /// which file the (otherwise identical-looking) Files picker is asking for.
    private var needsVideoStep: Bool { pendingVideoURL == nil }

    private var localStepDescription: String {
        if !needsVideoStep {
            return String(localized: "search.step_2_of_2_choose")
        }
        return addSubtitleUpFront
            ? String(localized: "search.step_1_of_2_choose")
            : String(localized: "search.pick_a_video_from_files")
    }

    private var localEntryView: some View {
        VStack(spacing: 20) {
            IconView("folder.badge.plus")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            VStack(spacing: 4) {
                Text("search.play_a_local_file")
                    .font(.headline)
                Text(localStepDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Toggle("search.add_subtitle_file", isOn: $addSubtitleUpFront)
                .toggleStyle(.switch)
                .switchTint()
                .fixedSize()
                .disabled(!needsVideoStep)   // locked once a video is staged; clear it to change
                .onChangeOf(addSubtitleUpFront) { _ in clearStagedVideo() }

            // Feedback: show the staged video (and let the user drop it) before the subtitle step.
            if let title = pendingVideoTitle {
                HStack(spacing: 8) {
                    IconView("film.fill")
                        .foregroundStyle(.green)
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        clearStagedVideo()
                    } label: {
                        IconView("xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            Button {
                importPhase = needsVideoStep ? .video : .subtitle
                showFileImporter = true
            } label: {
                Label(needsVideoStep ? String(localized: "search.choose_video_file") : String(localized: "search.choose_subtitle_file"),
                      icon: needsVideoStep ? "play.rectangle.on.rectangle" : "captions.bubble")
                    .font(.headline)
                    .foregroundStyle(platformBackground)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            // On the subtitle step, allow playing the staged video without one.
            if !needsVideoStep {
                Button("search.play_without_subtitle") { playStaged(subtitle: nil) }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.2), value: pendingVideoURL)
        #if !os(tvOS)
        .importsFile(isPresented: $showFileImporter,
                     types: importPhase == .subtitle ? subtitleContentTypes : videoContentTypes) { result in
            switch importPhase {
            case .video:
                guard case .success(let url) = result else { return }
                if addSubtitleUpFront {
                    // Stage: copy now (the picker's scope is transient) and move to the subtitle step.
                    pendingVideoTitle = url.deletingPathExtension().lastPathComponent
                    pendingVideoURL = LocalPlaybackCoordinator.shared.importVideo(from: url) ?? url
                } else {
                    LocalPlaybackCoordinator.shared.playPickedVideo(url, subtitle: nil)
                }
            case .subtitle:
                // Cancelling leaves the user on the subtitle step (they can retry or skip).
                guard case .success(let url) = result else { return }
                playStaged(subtitle: LocalPlaybackCoordinator.shared.importSubtitle(from: url))
            }
        }
        #endif
    }

    /// Launches the staged video with an optional subtitle, then resets the staged state.
    private func playStaged(subtitle: SubtitleTrack?) {
        guard let video = pendingVideoURL else { return }
        LocalPlaybackCoordinator.shared.launch(videoURL: video, subtitle: subtitle, resumeFrom: nil)
        pendingVideoURL = nil
        pendingVideoTitle = nil
        pendingSubtitle = nil
    }

    /// Drops a staged (already-copied) video and reclaims its copy.
    private func clearStagedVideo() {
        if let url = pendingVideoURL, let name = LocalPlaybackCoordinator.shared.importName(for: url) {
            LocalPlaybackCoordinator.shared.removeImport(name: name)
        }
        pendingVideoURL = nil
        pendingVideoTitle = nil
        pendingSubtitle = nil
    }

    private var videoContentTypes: [UTType] {
        [.movie, .video, .mpeg4Movie, .quickTimeMovie, .data]
    }

    private var subtitleContentTypes: [UTType] {
        var types: [UTType] = [.plainText, .text, .data]
        if let vtt = UTType(filenameExtension: "vtt") { types.insert(vtt, at: 0) }
        if let srt = UTType(filenameExtension: "srt") { types.insert(srt, at: 0) }
        for ext in ["ass", "ssa"] { if let type = UTType(filenameExtension: ext) { types.insert(type, at: 0) } }
        return types
    }

    // MARK: - Results Grid
    @ViewBuilder private var jellyfinShelf: some View {
        if !jellyfin.items.isEmpty { JellyfinMatchesShelf(items: jellyfin.items) }
    }

    private var resultsView: some View {
        ScrollView {
            jellyfinShelf
            CardGrid(columns: columns) {
                if !vm.aniListResults.isEmpty {
                    ForEach(vm.aniListResults) { media in
                        CardLink {
                            AniListDetailView(mediaId: media.id, preloadedMedia: media)
                        } card: {
                            AniListCardView(media: media)
                        }
                        .onAppear { vm.loadMoreResults(after: media) }
                    }
                } else {
                    ForEach(vm.moduleResults) { item in
                        CardLink {
                            if moduleManager.activeModule?.hasChapters == true {
                                MangaDetailView(item: item)
                            } else {
                                DetailView(item: item)
                            }
                        } card: {
                            AnimeCardView(item: item)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
            .animation(.easeInOut(duration: 0.25), value: vm.resultCount)
        }
        .softScrollEdges()
    }

    // MARK: - Simkl Results
    private var simklResultsView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                jellyfinShelf
                if !vm.simklFailedKinds.isEmpty {
                    Text("search.couldnt_search_on_simkl \(ListFormatter.localizedString(byJoining: vm.simklFailedKinds.map(\.simklKindTitle)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
                // Signed out, the anime come from the tracker.
                if !vm.aniListResults.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(MediaKind.anime.simklKindTitle)
                            .font(.title3.weight(.bold))
                            .padding(.horizontal, 16)
                        CardGrid(columns: columns) {
                            ForEach(vm.aniListResults) { media in
                                CardLink { MediaDestination(media: media) } card: { AniListCardView(media: media) }
                            }
                        }
                    }
                }
                ForEach(vm.simklSections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.kind.simklKindTitle)
                            .font(.title3.weight(.bold))
                            .padding(.horizontal, 16)
                        CardGrid(columns: columns) {
                            ForEach(section.items.compactMap { SimklSearch.cardMedia($0, kind: section.kind) }, id: \.id) { media in
                                CardLink {
                                    if section.kind == .anime {
                                        SimklAnimeOpener(seed: media)
                                    } else if let tmdbID = media.tmdbID {
                                        SignedOutTitleOpener(tmdbID: tmdbID, kind: section.kind, seed: media)
                                    } else {
                                        MediaDestination(media: media)
                                    }
                                } card: {
                                    AniListCardView(media: media)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .softScrollEdges()
    }

    // MARK: - Loading View
    @ViewBuilder private var loadingView: some View {
        if usesFullScreen {
            CardGridLoading()
        } else {
            VStack(spacing: 12) {
                ProgressView()
                    .scaleEffect(1.2)
                Text("search.searching")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - History View
    private var historyView: some View {
        List {
            Section {
                ForEach(history.queries, id: \.self) { query in
                    Button {
                        vm.query = query
                        history.add(query)
                        vm.search(usingModule: usingModule)
                    } label: {
                        Label(query, icon: "clock")
                            .foregroundStyle(.primary)
                    }
                    .listRowBackground(usesFullScreen ? Color.clear : nil)
                    #if !os(tvOS)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            history.remove(query)
                        } label: {
                            Label("common.delete", icon: "trash")
                        }
                        .tint(.red)
                    }
                    #endif
                }
            } header: {
                HStack {
                    Text("search.recent_searches")
                    Spacer()
                    Button("downloads.clear_all") { history.clear() }
                        .font(.caption)
                        .textCase(nil)
                }
            }
        }
        .softScrollEdges()
        #if os(iOS)
        .listStyle(.insetGrouped)
        #elseif !os(tvOS)
        .listStyle(.inset)
        #endif
    }

    // MARK: - Empty State
    @ViewBuilder
    private func emptyStateView(icon: String, title: String, subtitle: String) -> some View {
        if usesFullScreen {
            ContentUnavailableView(label: { Label(title, icon: icon) }, description: { Text(subtitle) })
        } else {
            VStack(spacing: 16) {
                IconView(icon)
                    .font(.system(size: 52))
                    .foregroundStyle(.secondary)
                VStack(spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Module Button

    /// The module button in the toolbar, left out when Settings hides it. Left out, not left
    /// empty: from iOS 26 an empty item still draws its glass.
    @ViewBuilder
    private func withModuleButton(_ content: some View) -> some View {
        if buttonStyle == .hidden {
            content
        } else {
            content.toolbarZoomSource("moduleList", in: moduleListZoom, placement: .automatic) {
                moduleButton
            }
        }
    }

    @ViewBuilder
    private var moduleButton: some View {
        Button {
            showModuleList = true
        } label: {
            HStack(spacing: 6) {
                // Icon container (rounded)
                Group {
                    if usingModule {
                        if let iconUrlString = moduleManager.activeModule?.iconUrl, !iconUrlString.isEmpty {
                            CachedAsyncImage(urlString: iconUrlString)
                        } else {
                            fallbackIcon
                        }
                    } else {
                        CachedAsyncImage(urlString: shownProvider.iconURL)
                            // Simkl's icon is a dark tile with a see-through "S": on white.
                            .background(shownProvider == .simkl ? Color.white : Color.clear)
                    }
                }
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .background(
                    (usingModule ? Color.secondary.opacity(0.1) : Color.primary.opacity(0.1)),
                    in: RoundedRectangle(cornerRadius: 4)
                )

                // Text label
                if buttonStyle != .iconOnly {
                    Text(usingModule ? (moduleManager.activeModule?.sourceName ?? String(localized: "modules.module")) : shownProvider.displayName)
                        .font(.callout)
                        .fontWeight(.medium)
                        // A toolbar item takes whatever width it asks for, so a long module name
                        // would run the button off the leading edge of the screen.
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 160, alignment: .leading)
                }
            }
            .foregroundStyle(.primary)
        }
    }

    private var fallbackIcon: some View {
        IconView("puzzlepiece.extension")
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
    }
}

// MARK: - Local Import Phase
/// Which file the shared local-file importer is currently picking.
private enum LocalImportPhase { case video, subtitle }

// MARK: - Search History Manager
private final class SearchHistoryManager: ObservableObject {
    @Published private(set) var queries: [String] = []
    private let key = "searchHistory"
    private let maxItems = 20

    init() {
        queries = UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    func add(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        var updated = queries.filter { $0.lowercased() != q.lowercased() }
        updated.insert(q, at: 0)
        queries = Array(updated.prefix(maxItems))
        UserDefaults.standard.set(queries, forKey: key)
    }

    func remove(_ query: String) {
        queries.removeAll { $0 == query }
        UserDefaults.standard.set(queries, forKey: key)
    }

    func clear() {
        queries = []
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - Search Activation Observer
private struct SearchActivationObserver: View {
    @Environment(\.isSearching) private var isSearching
    let onActivate: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChangeOf(isSearching) { active in
                if active { onActivate() }
            }
    }
}

extension View {
    /// The navigation bar, and its buttons, stay while search is active. iOS hides it by default.
    @ViewBuilder
    func keepsToolbarWhileSearching() -> some View {
        if #available(iOS 17.1, macOS 14.1, tvOS 17.1, *) {
            searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            self
        }
    }
}

// MARK: - Conditional Searchable
/// Applies `.searchable` only when enabled, so the local-playback module can hide
/// the search bar entirely instead of showing an inert field.
private struct ConditionalSearchable: ViewModifier {
    let enabled: Bool
    @Binding var text: String
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: String(localized: "search.search_anime"))
        } else {
            content
        }
    }
}

// MARK: - AniList Card
struct AniListCardView: View {
    let media: Media
    @Environment(\.usesFullScreenGrid) private var isCompact

    var body: some View {
        if isCompact {
            CompactPosterCard(title: media.title.displayTitle, score: media.averageScore) { TVDBPosterImage(media: media) }
        } else {
            large
        }
    }

    private var large: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay(
                ZStack {
                    TVDBPosterImage(media: media)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.5),
                            .init(color: .black.opacity(0.92), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .hiddenWithCardTitles()
                }
            )
            .overlay(alignment: .bottomLeading) {
                CardTitle(media.title.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .hiddenWithCardTitles()
            }
            .overlay(alignment: .topTrailing) {
                if let score = media.averageScore {
                    Label("\(score)%", icon: "star.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
            .contentShape(Rectangle())
            .fullTitleContextMenu(media.title.displayTitle)
    }
}
