import AuthenticationServices
import SwiftUI

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case score      = "My Rating"
    case updated    = "Last Updated"
    case progress   = "Progress"
    case title      = "Title"

    var id: String { rawValue }

    /// The raw value is what's stored; this is what the menu shows.
    var title: String {
        switch self {
        case .score:    return String(localized: "library.my_rating")
        case .updated:  return String(localized: "library.last_updated")
        case .progress: return String(localized: "common.progress")
        case .title:    return String(localized: "common.title")
        }
    }
}

struct LibraryView: View {
    @StateObject private var vm = LibraryViewModel()
    @ObservedObject private var anilistAuth = AniListAuthManager.shared
    @ObservedObject private var malAuth = MALAuthManager.shared
    @ObservedObject private var simklAuth = SimklAuthManager.shared
    @ObservedObject private var providerManager = ProviderManager.shared
    @State private var showProfile = false
    /// What sheets grow out of: an entry's row for its edit sheet, the account chip for the
    /// profile and notifications, the sort menu for collections.
    @Namespace private var sheetZoom
    @State private var showNotifications = false
    @StateObject private var profileVM = ProfileViewModel()
    @State private var searchText = ""
    @AppStorage("librarySortOrder") private var sortOrderRaw: String = LibrarySortOrder.score.rawValue
    @AppStorage("librarySortAscending") private var sortAscending = false
    @ObservedObject private var localLibrary = LocalLibraryManager.shared
    @ObservedObject private var newEpisodes = NewEpisodeTracker.shared
    @AppStorage(NewEpisodeTracker.firstKey) private var newEpisodesFirst = false
    /// Posters in a grid instead of rows.
    #if os(macOS)
    // Posters suit a window; rows were made for a phone's width.
    @AppStorage("libraryGridLayout") private var gridLayout = true
    #else
    @AppStorage("libraryGridLayout") private var gridLayout = false
    #endif
    #if !os(tvOS)
    /// The new design's posters over artwork, instead of rows.
    @AppStorage("libraryWallLayout") private var wallLayout = true
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @AppStorage(DetailLayoutSetting.fullScreenWideKey) private var fullScreenWide = false
    @State private var isSearchingWall = false
    /// The wall's pages scrolled down from their top.
    @State private var scrolledWalls: Set<WallPage> = []
    /// For the lists beside the one showing: a title in both would open out of either.
    @Namespace private var besideZoom
    @ObservedObject private var continueWatching = ContinueWatchingManager.shared
    #endif
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The title a grid card opened: cards share a List row, so they navigate from code.
    @State private var gridDestination: LibraryEntry?
    @State private var gridLinkActive = false
    #if os(macOS)
    @State private var libraryWidth: CGFloat = 1_000
    #endif
    @AppStorage("localScoreFormat") private var localScoreFormatRaw: String = ScoreFormat.point10Decimal.rawValue

    private var sortOrder: LibrarySortOrder {
        LibrarySortOrder(rawValue: sortOrderRaw) ?? .score
    }
    @AppStorage(SyncTargets.key) private var syncTargetsRaw = ""
    /// AniList ↔ MyAnimeList mirroring — now one pair within `SyncTargets`.
    private var dualSync: Bool { SyncTargets.mirrors(.anilist, .mal, in: SyncTargets.decode(syncTargetsRaw)) }
    @State private var selectedGenres: Set<String> = []
    @State private var selectedEntry: LibraryEntry?
    @State private var simklSearch: SimklSearchRequest?
    @State private var pendingEntry: LibraryEntry?
    @State private var showProviderPicker = false
    @State private var showManageCollections = false
    @StateObject private var collectionEditor = CollectionEditor()
    @State private var showNewCollection = false
    @State private var newCollectionName = ""
    /// The title a new collection is made for, when it's made from one's menu.
    @State private var newCollectionEntry: LibraryEntry?
    @State private var removingEntry: LibraryEntry?
    @State private var otherEntry: LibraryEntry?
    @State private var otherMedia: Media?
    @State private var showOtherSheet = false
    @State private var isLoadingOtherEntry = false
    // Manga navigation: provider-synced rows resolve to a module asynchronously,
    // so manga taps drive a programmatic NavigationLink rather than an eager one.
    @State private var pendingMangaItem: SearchItem?
    /// The module the manga was saved from, which its page has to load it with.
    @State private var pendingMangaModuleId: String?
    @State private var mangaLinkActive = false
    @State private var resolvingMangaId: Int?
    @State private var pendingAniListMangaMedia: Media?
    @State private var aniListMangaLinkActive = false
    #if os(iOS)
    @State private var presentationWindow: UIWindow?
    #endif

    @AppStorage(LibraryViewModel.includesMyLibraryKey) private var includesMyLibrary = true

    @AppStorage("libraryStatusOrder") private var statusOrderRaw: String = MediaListStatus.allCases.map(\.rawValue).joined(separator: ",")

    /// The account the library UI should present right now: the provider whose list is on
    /// screen, or — when that one isn't signed in — whichever one is.
    private var activeProviderType: ProviderType {
        // The Simkl list is Simkl's account, whichever provider is primary.
        if vm.source == .simkl { return .simkl }

        // Follows the library actually on screen, which is `vm.source` — deliberately fetched
        // provider-direct, so it never falls back to the other service the way content
        // elsewhere does.
        //
        // It used to switch to `fallback` whenever `ProviderManager.fallbackActive` was set,
        // which is a global flag any *other* call can raise — Home falling back during an
        // AniList outage, for instance. The Library's list stayed on the provider you picked
        // while its toolbar flipped to the other account, so selecting AniList showed the
        // AniList library under a MyAnimeList avatar and username.
        let nominal: ProviderType = {
            if case .provider(let source) = vm.source { return source }
            return providerManager.primary?.providerType ?? .anilist
        }()

        // A provider you aren't signed into can't drive the account UI — the username, the
        // avatar, the notifications bell, the Sign In button. Being signed into AniList while
        // MyAnimeList was the active provider made the toolbar offer a sign-in for an account
        // that *was* already connected, just not the one this happened to be pointed at.
        if !isSignedIn(nominal),
           let signedIn = ProviderType.userProviders.first(where: { isSignedIn($0) }) {
            return signedIn
        }
        return nominal
    }

    private var isActiveProviderAuthenticated: Bool {
        isSignedIn(activeProviderType)
    }

    private var localScoreFormat: ScoreFormat { ScoreFormat(rawValue: localScoreFormatRaw) ?? .point10Decimal }

    /// The format a title's score is in: a service's list can hold My Library's titles too.
    private func scoreFormat(for entry: LibraryEntry) -> ScoreFormat {
        vm.isOnDevice(entry) ? localScoreFormat : scoreFormat
    }

    private var scoreFormat: ScoreFormat {
        if vm.isLocal { return localScoreFormat }
        return activeProviderType == .anilist ? anilistAuth.scoreFormat : .point10
    }

    private var displayUsername: String {
        let name: String
        switch activeProviderType {
        case .mal:   name = malAuth.username ?? String(localized: "common.profile")
        case .simkl: name = simklAuth.username ?? "Simkl"
        default:     name = anilistAuth.username ?? String(localized: "common.profile")
        }
        return name.count > 15 ? String(name.prefix(15)) + "…" : name
    }

    private var activeAvatarURL: String? {
        switch activeProviderType {
        case .mal:   return malAuth.avatarURL
        case .simkl: return simklAuth.avatarURL
        default:     return anilistAuth.avatarURL
        }
    }

    private var orderedStatuses: [MediaListStatus] {
        let saved = statusOrderRaw.components(separatedBy: ",").compactMap(MediaListStatus.init(rawValue:))
        let missing = MediaListStatus.allCases.filter { !saved.contains($0) }
        return vm.source.statuses(in: saved + missing, for: vm.mediaType)
    }

    private var availableGenres: [String] {
        var seen = Set<String>()
        let entries = vm.entries.filter { seen.insert($0.media.uniqueId).inserted }
        var genres = Set<String>()
        for entry in entries {
            for genre in (entry.media.genres ?? []) { genres.insert(genre) }
        }
        return genres.sorted()
    }

    private var displayedEntries: [LibraryEntry] {
        arranged(searchText.isEmpty ? vm.entries : vm.searchable)
    }

    /// Entries searched, filtered by genre and sorted.
    private func arranged(_ searched: [LibraryEntry]) -> [LibraryEntry] {
        var seen = Set<String>()
        // My Library mixes AniList's and MyAnimeList's numbers, so the number alone isn't enough.
        var entries = searched.filter { seen.insert($0.media.uniqueId).inserted }
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            entries = entries.filter {
                ($0.media.title.english?.lowercased().contains(q) ?? false) ||
                ($0.media.title.romaji?.lowercased().contains(q) ?? false)
            }
        }
        if !selectedGenres.isEmpty {
            entries = entries.filter { entry in
                let genres = Set(entry.media.genres ?? [])
                return !selectedGenres.isDisjoint(with: genres)
            }
        }
        entries.sort {
            switch sortOrder {
            case .title:
                let a = $0.media.title.displayTitle.lowercased()
                let b = $1.media.title.displayTitle.lowercased()
                return sortAscending ? a < b : a > b
            case .progress:
                return sortAscending ? $0.progress < $1.progress : $0.progress > $1.progress
            case .score:
                let a = $0.displayScore(in: scoreFormat(for: $0))
                let b = $1.displayScore(in: scoreFormat(for: $1))
                return sortAscending ? a < b : a > b
            case .updated:
                let a = $0.updatedAt ?? 0
                let b = $1.updatedAt ?? 0
                return sortAscending ? a < b : a > b
            }
        }
        if newEpisodesFirst {
            // Shows with episodes to catch up on lead, each half in the order chosen above.
            let behind = entries.filter { newEpisodes.unwatched($0) > 0 }
            if !behind.isEmpty {
                entries = behind + entries.filter { newEpisodes.unwatched($0) == 0 }
            }
        }
        return entries
    }

    var body: some View {
        // `libraryContent` is the single, always-present NavigationStack child so the
        // `.searchable` bar stays attached to the navigation bar across push/pop (matching
        // the working SearchView pattern). Logged-out users default to the local source, so
        // there's always something to show; sign-in lives in the toolbar + Settings.
        NavigationStack {
            libraryContent
                #if os(macOS)
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { libraryWidth = geo.size.width }
                            .onChangeOf(geo.size.width) { libraryWidth = $0 }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .reloadPage)) { _ in
                    Task { await refreshLibrary() }
                }
                #endif
        }
    }

    // MARK: - Sort menu

    private var sortMenu: some View {
        Menu {
            sortMenuContent
        } label: {
            HStack(spacing: 3) {
                IconView("arrow.up.arrow.down")
                    .font(.subheadline)
                IconView(sortAscending ? "chevron.up" : "chevron.down")
                    .font(.caption)
            }
        }
    }

    /// Whether the picked layout is the posters one: the wall in the new design, the grid in the old.
    private var postersLayout: Binding<Bool> {
        #if !os(tvOS)
        if DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass) { return $wallLayout }
        #endif
        return $gridLayout
    }

    @ViewBuilder
    private var sortMenuContent: some View {
        Section("common.sort_by") {
            ForEach(LibrarySortOrder.allCases) { order in
                Button {
                    if sortOrder == order { sortAscending.toggle() } else { sortOrderRaw = order.rawValue; sortAscending = false }
                } label: {
                    HStack {
                        Text(order.title)
                        if sortOrder == order {
                            IconView(sortAscending ? "chevron.up" : "chevron.down")
                        }
                    }
                }
            }
        }
        Section {
            Toggle(isOn: $newEpisodesFirst) {
                Label("library.new_episodes_first", icon: "sparkles.tv")
            }
            if !vm.isLocal {
                Toggle(isOn: $includesMyLibrary) {
                    Label("library.include_my_library", icon: "bookmark")
                }
            }
        }
        Section("settings.layout") {
            Picker("settings.layout", selection: postersLayout) {
                Label("library.list", icon: "list.bullet").tag(false)
                Label("library.grid", icon: "square.grid.3x2").tag(true)
            }
            .pickerStyle(.inline)
        }
    }

    // MARK: - Profile unavailable

    /// Shown when an account is signed in but its profile never arrived.
    ///
    /// The name, avatar and user id come only from `fetchViewer`, which needs the API — so
    /// signing in while AniList has its API switched off leaves a session with no identity
    /// attached to it. The toolbar then reads "Profile" with no picture, and this sheet used to
    /// have no branch for the case at all, so it opened completely empty and looked broken.
    private var profileUnavailable: some View {
        // Waiting doesn't help when AniList refuses the saved sign-in; signing in again does.
        let isRefused = activeProviderType == .anilist && anilistAuth.needsReauthentication
        return ContentUnavailableView {
            Label("library.profile_unavailable", icon: "person.crop.circle.badge.exclamationmark")
        } description: {
            if isRefused {
                Text("shared.anilist_didnt_accept_your_sign")
            } else {
                Text("library.youre_signed_in_but_hasnt \(activeProviderType.displayName)")
            }
        } actions: {
            #if !os(tvOS)
            if isRefused {
                Button("settings.sign_in_again") { signIn(to: .anilist) }
            }
            #endif
            Button("library.try_again") {
                Task { await AniListAuthManager.shared.fetchViewer() }
            }
        }
        .fullScreenState()
    }

    // MARK: - Sign in

    /// Both trackers, offered explicitly.
    ///
    /// Signing in used to go to whichever provider the library happened to be pointed at, with
    /// no way to say you meant the other one — so someone who wanted MyAnimeList while AniList
    /// was active had nowhere to say so. Signing in already re-points the library at that
    /// provider (see the `isLoggedIn` handlers below), so picking one here is the whole action.
    @ViewBuilder
    private var signInMenuItems: some View {
        ForEach(ProviderType.userProviders, id: \.self) { type in
            Button {
                signIn(to: type)
            } label: {
                // An account that's already connected stays listed, so the menu always shows
                // both — but says so, rather than offering a sign-in that would do nothing.
                if isSignedIn(type) {
                    Label("library.signed_in \(type.displayName)", icon: "checkmark")
                } else {
                    Text(type.displayName)
                }
            }
            .disabled(isSignedIn(type))
        }
    }

    private func isSignedIn(_ type: ProviderType) -> Bool {
        switch type {
        case .anilist: return anilistAuth.isLoggedIn
        case .mal:     return malAuth.isLoggedIn
        case .simkl:   return simklAuth.isLoggedIn
        case .local:   return false
        }
    }

    /// Where the Library goes when the list on screen signs out.
    private var sourceAfterSignOut: LibrarySource {
        var signedIn: Set<ProviderType> = []
        if anilistAuth.isLoggedIn { signedIn.insert(.anilist) }
        if malAuth.isLoggedIn { signedIn.insert(.mal) }
        if simklAuth.isLoggedIn { signedIn.insert(.simkl) }
        return .afterSignOut(primary: providerManager.primary?.providerType, signedIn: signedIn)
    }

    /// The Simkl search the Simkl list's tabs offer for what's in the search bar.
    private var simklSearchRequest: SimklSearchRequest? {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard vm.source == .simkl, MediaKind.simklKinds.contains(vm.mediaType), !query.isEmpty else { return nil }
        return SimklSearchRequest(query: query, kind: vm.mediaType)
    }

    private func signIn(to type: ProviderType) {
        #if !os(tvOS)
        #if os(iOS)
        guard let window = presentationWindow else { return }
        #else
        guard let window = keyPresentationAnchor() else { return }
        #endif
        if type == .mal {
            MALAuthManager.shared.login(presentationAnchor: window)
        } else {
            AniListAuthManager.shared.login(presentationAnchor: window)
        }
        #endif
    }

    // MARK: - Login prompt

    private var loginPrompt: some View {
        VStack(spacing: 24) {
            Spacer()
            IconView("books.vertical.fill")
                .font(.system(size: 64))
                .foregroundStyle(.primary)
            // Neutral wording now that the button below offers both: naming one service here
            // while the menu lists two read as though the choice had already been made.
            Text("library.track_your_anime")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("library.sign_in_to_view_and")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Menu {
                signInMenuItems
            } label: {
                HStack(spacing: 6) {
                    Text("library.sign_in")
                    IconView("chevron.down").font(.subheadline)
                }
                .font(.headline)
                #if os(iOS)
                    .foregroundStyle(Color(.systemBackground))
                #else
                    // UIKit's system background isn't available here to invert the capsule's
                    // primary fill, so the label falls back to the secondary color.
                    .foregroundStyle(Color.secondary)
                #endif
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Color.primary, in: Capsule())
                .padding(.horizontal, 40)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .navigationTitle("common.library")
        #if os(iOS)
        .onAppear {
            presentationWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }
        }
        #endif
    }

    // MARK: - Filter menus

    /// Whether the status filter is off its default (default = `.current`, no custom list).
    private var isStatusFilterActive: Bool {
        vm.selectedCustomList != nil || vm.selectedStatus != .current
    }

    /// The status / custom-list picker items (shared by the macOS capsule and the iOS toolbar button).
    @ViewBuilder
    private var statusMenuContent: some View {
        Section("library.lists") {
            if vm.isLocal {
                Button { vm.selectAll() } label: {
                    HStack {
                        Text("common.all")
                        if vm.showsAll { IconView("checkmark") }
                    }
                }
            }
            ForEach(orderedStatuses) { status in
                Button {
                    vm.selectStatus(status)
                } label: {
                    HStack {
                        Text(status.displayName(for: vm.mediaType))
                        if vm.isShowing(status) {
                            IconView("checkmark")
                        }
                    }
                }
            }
        }
        if vm.isLocal || !vm.customListNames.isEmpty {
            Section("library.custom_lists") {
                ForEach(vm.customListNames, id: \.self) { name in
                    Button {
                        vm.selectCustomList(vm.selectedCustomList == name ? nil : name)
                    } label: {
                        HStack {
                            Label(name, icon: "list.star")
                            if vm.selectedCustomList == name {
                                IconView("checkmark")
                            }
                        }
                    }
                }
                if vm.isLocal {
                    Button {
                        showManageCollections = true
                    } label: {
                        Label("library.manage_collections", icon: "folder.badge.gearshape")
                    }
                }
            }
        }
    }

    /// The genre picker items (shared by the macOS capsule and the iOS toolbar button).
    @ViewBuilder
    private var genreMenuContent: some View {
        Section("library.genres") {
            if !selectedGenres.isEmpty {
                Button(role: .destructive) {
                    selectedGenres.removeAll()
                } label: {
                    Label("library.clear_all_filters", icon: "xmark.circle")
                }
            }
            ForEach(availableGenres, id: \.self) { genre in
                Button {
                    if selectedGenres.contains(genre) {
                        selectedGenres.remove(genre)
                    } else {
                        selectedGenres.insert(genre)
                    }
                } label: {
                    HStack {
                        Text(genre)
                        if selectedGenres.contains(genre) {
                            IconView("checkmark")
                        }
                    }
                }
            }
        }
    }

    /// macOS keeps the static switcher + capsule filter row; these wrap the shared menu content.
    @ViewBuilder
    private func statusFilterMenu() -> some View {
        Menu { statusMenuContent } label: {
            LibraryFilterLabel(
                systemImage: "line.3.horizontal.decrease",
                text: vm.selectedCustomList ?? vm.selectedStatus.displayName(for: vm.mediaType),
                isActive: isStatusFilterActive,
                collapsed: false
            )
        }
        .menuIndicator(.hidden)
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func genreFilterMenu() -> some View {
        Menu { genreMenuContent } label: {
            LibraryFilterLabel(
                systemImage: "tag",
                text: selectedGenres.isEmpty ? String(localized: "library.all_genres") : "\(selectedGenres.count) selected",
                isActive: !selectedGenres.isEmpty,
                collapsed: false
            )
        }
        .menuIndicator(.hidden)
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
    }

    /// The capsule filter row (List on the left, Genre on the right) shared by macOS and iOS.
    @ViewBuilder
    private var filterCapsuleRow: some View {
        HStack {
            if vm.isLocal {
                localListRow()
            } else {
                statusFilterMenu()
                Spacer()
            }
            if !availableGenres.isEmpty {
                genreFilterMenu()
            }
        }
    }

    /// The list on screen, for the wall's title and the empty state.
    private var listName: String {
        // A search in My Library goes through all of it.
        if vm.showsAll || (vm.isLocal && !searchText.isEmpty) { return String(localized: "common.my_library") }
        return name(of: vm.place(for: vm.mediaType), kind: vm.mediaType)
    }

    private func name(of place: LibraryListMemory.Place, kind: MediaKind) -> String {
        if place.all == true { return String(localized: "common.my_library") }
        return place.customList ?? place.status.displayName(for: kind)
    }

    /// The lists side by side: the statuses and custom lists, and in My Library everything and a new one.
    private func localListRow(margin: CGFloat = 0) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if vm.isLocal {
                        ListPill(title: String(localized: "common.all"), isSelected: vm.showsAll) { vm.selectAll() }
                            .id(Self.allPill)
                    }
                    ForEach(orderedStatuses) { status in
                        ListPill(title: status.displayName(for: vm.mediaType), isSelected: vm.isShowing(status)) {
                            vm.selectStatus(status)
                        }
                        .id(status.rawValue)
                    }
                    if !vm.isLocal {
                        ForEach(vm.customListNames, id: \.self) { name in
                            ListPill(title: name, isSelected: vm.selectedCustomList == name) { vm.selectCustomList(name) }
                                .id(Self.pillID(name))
                        }
                    }
                    ForEach(vm.isLocal ? localLibrary.collections : []) { collection in
                        ListPill(title: collection.name, isSelected: vm.selectedCustomList == collection.name) {
                            vm.selectCustomList(collection.name)
                        }
                        .id(Self.pillID(collection.name))
                        .contextMenu {
                            Button { collectionEditor.beginRename(collection) } label: {
                                Label("library.rename", icon: "pencil")
                            }
                            Button(role: .destructive) { collectionEditor.requestDelete(collection) } label: {
                                Label("common.delete", icon: "trash")
                            }
                        }
                    }
                    if vm.isLocal {
                        Button { startNewCollection(for: nil) } label: {
                            IconView("plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 36, height: 34)
                                .background(.ultraThinMaterial, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("library.new_collection")
                    }
                }
                .padding(.horizontal, margin)
            }
            .onAppear { proxy.scrollTo(shownPill, anchor: .center) }
            .onChangeOf(shownPill) { pill in withAnimation { proxy.scrollTo(pill, anchor: .center) } }
        }
    }

    private var shownPill: String {
        if vm.showsAll { return Self.allPill }
        return vm.selectedCustomList.map(Self.pillID) ?? vm.selectedStatus.rawValue
    }

    private static let allPill = "all"
    /// A collection may be named like a status.
    private static func pillID(_ collection: String) -> String { "collection-\(collection)" }

    private func startNewCollection(for entry: LibraryEntry?) {
        newCollectionName = ""
        newCollectionEntry = entry
        showNewCollection = true
    }

    private func createCollection() {
        let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let collection = localLibrary.createCollection(name: name)
        if let entry = newCollectionEntry {
            localLibrary.setMembership(uniqueId: entry.media.uniqueId, media: entry.media,
                                       inCollection: collection.id, member: true)
        }
    }

    /// The source's kinds as capsule pills — Anime | Manga, or Anime | Shows | Movies on Simkl —
    /// matching `LibrarySourceSwitcher`'s pill style.
    @ViewBuilder private var mediaTypeSegment: some View {
        HStack(spacing: 8) {
            ForEach(vm.source.mediaKinds, id: \.self) { kind in
                mediaTypePill(title: kind.pillTitle, systemImage: kind.pillIcon, kind: kind)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func mediaTypePill(title: String, systemImage: String, kind: MediaKind) -> some View {
        let selected = vm.mediaType == kind
        Button { vm.selectMediaType(kind) } label: {
            HStack(spacing: 6) {
                IconView(systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 16, height: 16)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(selected ? Color.primary.opacity(0.12) : Color.secondary.opacity(0.08)))
            .overlay(Capsule().strokeBorder(selected ? Color.primary.opacity(0.3) : Color.clear, lineWidth: 1))
            .foregroundStyle(selected ? Color.primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func openManga(_ entry: LibraryEntry) {
        if let source = entry.localSource, source.kind == .module {
            pendingMangaItem = SearchItem(
                title: entry.media.title.displayTitle,
                image: entry.media.coverImage.thumb ?? "",
                href: source.detailHref ?? "")
            pendingMangaModuleId = source.moduleId
            mangaLinkActive = true
        } else {
            pendingAniListMangaMedia = entry.media
            aniListMangaLinkActive = true
        }
    }

    /// Manga entries: tap opens the reader detail (resolving a module first for
    /// provider-synced rows); the pencil opens the edit sheet.
    @ViewBuilder
    private func mangaRow(_ entry: LibraryEntry) -> some View {
        LibraryRowView(entry: entry, scoreFormat: scoreFormat(for: entry)) {
            selectedEntry = entry
        }
        .zoomSource(entry.id, in: sheetZoom)
        .overlay(alignment: .center) {
            if resolvingMangaId == entry.media.id {
                ProgressView()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { openManga(entry) }
    }

    #if !os(tvOS)
    /// True when the scrolling list (rather than a loading / empty / error state) is on screen.
    private var showsLibraryList: Bool {
        !vm.isLoading && vm.error == nil && !displayedEntries.isEmpty
    }
    #endif

    // MARK: - Toolbar

    /// The account chip — notifications and profile, or signing in.
    @ViewBuilder
    private var accountToolbarItem: some View {
        if isActiveProviderAuthenticated {
            HStack(spacing: 10) {
                if activeProviderType == .anilist {
                    Button {
                        anilistAuth.unreadNotificationCount = 0
                        showNotifications = true
                    } label: {
                        IconView("bell")
                            .font(.system(size: 17, weight: .medium))
                            .notificationBadge(count: anilistAuth.unreadNotificationCount)
                    }
                    Divider().frame(height: 16)
                }

                Button {
                    showProfile = true
                } label: {
                    HStack(spacing: 6) {
                        if let url = activeAvatarURL {
                            CachedAsyncImage(urlString: url)
                                .frame(width: 28, height: 28)
                                .clipShape(Circle())
                        }
                        Text(displayUsername)
                            .font(.subheadline.weight(.medium))
                            .layoutPriority(1)
                    }
                }
                .buttonStyle(.plain)
                // There is no Simkl profile; on the Simkl list the chip only says whose it is.
                .allowsHitTesting(activeProviderType != .simkl)
            }
            .padding(.horizontal, 8)
        } else {
            Menu {
                signInMenuItems
            } label: {
                Text("library.sign_in")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    // MARK: - Empty state

    private var emptyStateTitle: LocalizedStringKey {
        searchText.isEmpty ? "library.nothing_here_yet" : "common.no_results"
    }

    private var emptyStateIcon: String {
        searchText.isEmpty ? "tray" : "magnifyingglass"
    }

    private var emptyStateDescription: String { emptyStateDescription(kind: vm.mediaType, listName: listName) }

    private func emptyStateDescription(kind: MediaKind, listName: String) -> String {
        let noun = kind.noun
        if !searchText.isEmpty {
            return String(localized: "library.no_matching \(noun) \(searchText)")
        }
        if vm.isLocal {
            return String(localized: "library.add_to_from_any_titles \(noun) \(listName)")
        }
        return String(localized: "library.add_to_on \(noun) \(listName) \(activeProviderType.displayName)")
    }

    // MARK: - Entries list

    /// Refreshes the AniList unread-notification count when signed in to AniList; no-op otherwise.
    private func refreshUnreadCountIfNeeded() async {
        if activeProviderType == .anilist && anilistAuth.isLoggedIn {
            await anilistAuth.refreshUnreadCount()
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: LibraryEntry) -> some View {
        Group {
            if entry.media.isManga {
                mangaRow(entry)
            } else if let source = entry.localSource, source.kind == .localFile {
                localFileRow(entry, source: source)
            } else {
                navigableRow(entry)
            }
        }
        .contextMenu {
            if vm.isOnDevice(entry) { entryMenu(entry) } else { FullTitleMenuItems(entry.media.title.displayTitle) }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if let quick = quickProgress(entry) {
                Button { Task { await quick.run() } } label: {
                    Label(quick.title, icon: quick.icon)
                }
                .tint(.green)
            }
        }
        #endif
    }

    /// The one-step progress a row's swipe and a card's menu offer: a movie watched, the next
    /// Simkl episode, or one more episode or chapter. Nil once a movie's done.
    private func quickProgress(_ entry: LibraryEntry) -> (title: String, icon: String, run: () async -> Void)? {
        if entry.media.simklTitleKind == .movie {
            guard entry.status != .completed else { return nil }
            return (String(localized: "detail.watched"), "checkmark.circle.fill", {
                await vm.update(entry: entry, status: .completed, progress: entry.progress, score: entry.score)
            })
        }
        if vm.isOnDevice(entry) {
            guard entry.status != .completed else { return nil }
            return (entry.media.isManga ? "+1 CH" : "+1 EP", "plus.circle.fill", {
                // Starts a planned title and finishes one at its last episode, as watching it does.
                let next = LocalLibraryManager.mergedTracking(
                    existingProgress: entry.progress, existingStatus: entry.status,
                    watchedEpisode: entry.progress + 1, totalEpisodes: entry.media.episodes,
                    isAiring: entry.media.status == "RELEASING")
                await vm.update(entry: entry, status: next.status, progress: next.progress,
                                score: entry.displayScore(in: scoreFormat(for: entry)))
            })
        }
        if entry.media.simklTitleKind == .tv {
            return ("+1 EP", "plus.circle.fill", { await markNextEpisode(entry) })
        }
        return (entry.media.isManga ? "+1 CH" : "+1 EP", "plus.circle.fill", {
            // Pass the score in the active format so the canonical value is preserved (not
            // reinterpreted in a new scale).
            await vm.update(entry: entry, status: entry.status, progress: entry.progress + 1,
                            score: entry.displayScore(in: scoreFormat(for: entry)))
        })
    }

    /// Module-scraped and AniList/MAL entries navigate to a detail screen (branched destination).
    @ViewBuilder
    private func navigableRow(_ entry: LibraryEntry) -> some View {
        ZStack {
            NavigationLink(destination: rowDestination(entry)) {
                EmptyView()
            }
            .opacity(0)

            LibraryRowView(entry: entry, scoreFormat: scoreFormat(for: entry)) {
                // "Edit on which service?" is about the AniList and MyAnimeList lists; a Simkl row edits Simkl.
                if case .provider = vm.source, !vm.isOnDevice(entry), anilistAuth.isLoggedIn, malAuth.isLoggedIn, !dualSync {
                    pendingEntry = entry
                    showProviderPicker = true
                } else {
                    selectedEntry = entry
                }
            }
            .zoomSource(entry.id, in: sheetZoom)
        }
    }

    private func rowDestination(_ entry: LibraryEntry) -> some View {
        rowDestinationPage(entry)
            .onAppear { newEpisodes.markOpened(entry) }
    }

    @ViewBuilder
    private func rowDestinationPage(_ entry: LibraryEntry) -> some View {
        if let source = entry.localSource, source.kind == .module {
            DetailView(
                item: SearchItem(
                    title: entry.media.title.displayTitle,
                    image: entry.media.coverImage.thumb ?? "",
                    href: source.detailHref ?? ""
                ),
                moduleId: source.moduleId
            )
        } else if let kind = entry.media.simklTitleKind {
            SimklTitlePage(simklID: entry.id, kind: kind, seedTitle: entry.media.title.displayTitle,
                           seedPosterURL: entry.media.coverImage.large)
        } else if entry.media.provider == .simkl {
            SimklLibraryEntryPage(entry: entry)
        } else {
            AniListDetailView(mediaId: entry.media.id, preloadedMedia: entry.media)
        }
    }

    /// Local imported files have no detail screen — tapping the row resumes playback.
    @ViewBuilder
    private func localFileRow(_ entry: LibraryEntry, source: LocalSource) -> some View {
        LibraryRowView(entry: entry, scoreFormat: scoreFormat(for: entry)) {
            selectedEntry = entry   // tap the row content → edit sheet
        }
        .zoomSource(entry.id, in: sheetZoom)
        .contentShape(Rectangle())
        .onTapGesture { resumeLocalFile(source) }
    }

    private func resumeLocalFile(_ source: LocalSource) {
        #if os(iOS)
        guard let name = source.localImportName else { return }
        if let url = LocalPlaybackCoordinator.shared.resolveImport(name: name) {
            LocalPlaybackCoordinator.shared.launch(videoURL: url, subtitle: nil, resumeFrom: 0)
        } else {
            ToastManager.shared.show(message: String(localized: "shared.file_moved_or_unavailable_remove"), type: .error)
        }
        #endif
    }

    /// A show's swipe: the episode after the furthest one watched, rolling into the next season.
    private func markNextEpisode(_ entry: LibraryEntry) async {
        guard !SimklAuthManager.shared.needsReauthorization else {
            SimklNotice.failed(SimklError.readOnly)
            return
        }
        do {
            let episodes = try await SimklCatalog.loadEpisodes(simklID: entry.id)
            let watched = SimklEpisodePlanner.watched(status: entry.status, recorded: entry.watchedEpisodes,
                                                      episodes: episodes)
            guard let next = SimklEpisodePlanner.next(after: watched, in: episodes) else {
                SimklNotice.info(String(localized: "library.no_aired_episode_after_the"))
                return
            }
            var newWatched = watched
            newWatched.insert(next)
            let delivered = try await SimklLibraryService.shared.saveTitle(
                entry.id, kind: .tv,
                status: SimklEpisodePlanner.statusAfterTick(current: entry.status, marking: true),
                score: entry.score,
                episodes: SimklEpisodePlan(marks: [SimklSeasonMark(number: next.season, episodes: [next.episode])],
                                           unmarks: [], watched: newWatched))
            if !delivered { SimklNotice.queued() }
        } catch {
            SimklNotice.failed(error)
        }
        await vm.load()
    }

    private var entriesList: some View {
        List {
            #if os(iOS)
            // The header rows live in the List in every state — loading, empty and error too —
            // so the List is always the first scroll view on screen. The source switcher scrolls
            // sideways, and a horizontal scroll view ahead of the List takes over the
            // `.searchable` bar, which opening a show then tears down (b49f014).
            LibrarySourceSwitcher(selected: vm.source) { vm.selectSource($0) }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            mediaTypeSegment
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            filterCapsuleRow
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            if showsLibraryList {
                entryRows
            } else {
                statusContent
                    .frame(maxWidth: .infinity, minHeight: 320)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    // Only Retry itself responds; a List otherwise turns a row's lone button
                    // into a tap target for the whole row.
                    .buttonStyle(.borderless)
            }
            if let request = simklSearchRequest {
                Button {
                    simklSearch = request
                } label: {
                    Label("library.search_simkl_for \(request.query)", icon: "magnifyingglass")
                }
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            }
            #else
            entryRows
            if let request = simklSearchRequest {
                Button {
                    simklSearch = request
                } label: {
                    Label("library.search_simkl_for \(request.query)", icon: "magnifyingglass")
                }
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            }
            #endif
        }
        .softScrollEdges()
        .listStyle(.plain)
        .gooeyRefreshable { await refreshLibrary() }
    }

    private func refreshLibrary() async {
        // An explicit user request, so it always checks — the away-time throttle is
        // for automatic checks only. On the Simkl list the reload below is that check, and
        // shows what went wrong; checking here as well would spend a second request.
        if vm.source != .simkl { await SimklLibraryService.shared.refreshNow() }
        async let count: Void = refreshUnreadCountIfNeeded()
        await vm.refresh()
        await count
    }

    @ViewBuilder
    private var entryRows: some View {
        if gridLayout {
            gridRows
        } else {
            ForEach(displayedEntries, id: \.media.uniqueId) { entry in
                entryRow(entry)
            }
        }
    }

    // MARK: - Grid

    private var gridColumns: Int {
        #if os(iOS)
        horizontalSizeClass == .regular ? 6 : 3
        #elseif os(macOS)
        // As many ~170-point posters as the window's width holds.
        max(3, min(10, Int((libraryWidth - 32) / 170)))
        #else
        6
        #endif
    }

    #if os(iOS)
    /// The grid, in a scroll view of its own rather than the List. As List rows (a row per line
    /// of posters) holding a card lifted the whole line, so the menu seemed to belong to the
    /// row. The header rows come first in it, as in the List, so this scroll view is still the
    /// first on screen and keeps the search bar.
    private var gridScroll: some View {
        ScrollView {
            VStack(spacing: 0) {
                LibrarySourceSwitcher(selected: vm.source) { vm.selectSource($0) }
                    .padding(.top, 4).padding(.bottom, 6)
                mediaTypeSegment
                    .padding(.horizontal, 16).padding(.bottom, 6)
                filterCapsuleRow
                    .padding(.horizontal, 16).padding(.bottom, 10)
                if showsLibraryList {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                             count: gridColumns),
                              spacing: 18) {
                        ForEach(displayedEntries, id: \.media.uniqueId) { entry in
                            gridCard(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                } else {
                    statusContent
                        .frame(maxWidth: .infinity, minHeight: 320)
                }
                if let request = simklSearchRequest {
                    Button {
                        simklSearch = request
                    } label: {
                        Label("library.search_simkl_for \(request.query)", icon: "magnifyingglass")
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.bottom, 24)
        }
        .softScrollEdges()
        .gooeyRefreshable { await refreshLibrary() }
    }

    #endif

    #if !os(tvOS)
    /// A card: tap opens it, the pencil edits it, holding it offers both and a quick +1.
    private func gridCard(_ entry: LibraryEntry) -> some View {
        Button { openFromGrid(entry) } label: {
            LibraryGridCard(entry: entry, scoreFormat: scoreFormat(for: entry))
        }
        .buttonStyle(PressStyle())
        .overlay(alignment: .topLeading) {
            // Over the poster's corner, outside the card's own button so it isn't swallowed.
            GeometryReader { geo in
                Button { editEntry(entry) } label: {
                    IconView("pencil")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.55), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("common.edit_name \(entry.media.title.displayTitle)")
                // Bottom-right of the 2:3 poster, above the progress bar on its edge.
                .position(x: geo.size.width - 20, y: geo.size.width * 1.5 - 30)
            }
        }
        .zoomSource(entry.id, in: sheetZoom)
        #if os(iOS)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
        #endif
        .contextMenu { entryMenu(entry) }
    }
    #endif

    /// The grid, a List row per line of posters, so the List stays lazy and keeps the search bar.
    private var gridRows: some View {
        let columns = gridColumns
        let entries = displayedEntries
        let lines = stride(from: 0, to: entries.count, by: columns).map {
            Array(entries[$0..<min($0 + columns, entries.count)])
        }
        return ForEach(lines, id: \.first?.media.uniqueId) { line in
            HStack(alignment: .top, spacing: 12) {
                ForEach(line, id: \.media.uniqueId) { entry in
                    LibraryGridCard(entry: entry, scoreFormat: scoreFormat(for: entry))
                        .zoomSource(entry.id, in: sheetZoom)
                        .contentShape(Rectangle())
                        .onTapGesture { openFromGrid(entry) }
                        .contextMenu { entryMenu(entry) }
                }
                // Keeps a short last line's posters the same size as the rest.
                ForEach(line.count..<columns, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            #if !os(tvOS)
            .listRowSeparator(.hidden)
            #endif
            .listRowBackground(Color.clear)
        }
    }

    #if !os(tvOS)
    // MARK: - iPad and Mac

    private var usesWide: Bool {
        wallLayout && DetailLayoutSetting.usesCinematic(enabled: !fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    /// The page of an iPad and a Mac, built like Home: the title gone on with last over its artwork,
    /// then the lists in one line and every title as a poster.
    private var wide: some View {
        let entries = displayedEntries
        let isSearching = isSearchingWall || !searchText.isEmpty
        let resumable = isSearching || !showsLibraryList ? nil : lastWatched(in: entries)
        let lead = isSearching || !showsLibraryList ? nil : resumable?.entry ?? entries.first
        // While another list loads the top keeps its height, so the lists don't jump.
        return WideWall(heroID: lead?.media.uniqueId ?? (vm.isLoading ? "loading" : nil),
                        onRefresh: { await refreshLibrary() }, backdrop: {
            if let lead {
                WideArtwork(imageURL: lead.media.coverImage.extraLarge ?? lead.media.coverImage.large ?? "",
                            media: lead.media)
            }
        }, hero: {
            if let lead { wideHero(lead, resuming: resumable?.item) }
        }, rows: {
            wideControls
            if showsLibraryList {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)], spacing: 24) {
                    ForEach(entries, id: \.media.uniqueId) { gridCard($0) }
                }
                .padding(.horizontal, CinematicMetrics.margin)
            } else {
                statusContent.frame(maxWidth: .infinity, minHeight: 320)
            }
            if let request = simklSearchRequest {
                Button { simklSearch = request } label: {
                    Label("library.search_simkl_for \(request.query)", icon: "magnifyingglass").frame(minHeight: 44)
                }
                .pressable()
                .frame(maxWidth: .infinity)
            }
        })
    }

    private func wideHero(_ entry: LibraryEntry, resuming item: ContinueWatchingItem?) -> some View {
        let card = LibraryGridCard(entry: entry, scoreFormat: scoreFormat(for: entry))
        return VStack(alignment: .leading, spacing: 16) {
            TVDBTitleLogoView(media: entry.media, maxHeight: 150, maxWidth: 460, alignment: .leading,
                              fallbackFont: .largeTitle.weight(.heavy))
                .frame(maxWidth: 460, alignment: .leading)
            WideProgressLine(text: card.progressText, fraction: card.fraction)
            HStack(spacing: 12) {
                Button {
                    if let item { ContinueWatchingResume.resume(item) } else { openFromGrid(entry) }
                } label: {
                    WideCapsuleLabel(title: item == nil ? String(localized: "library.open") : String(localized: "shared.continue"),
                                     icon: item == nil ? "arrow.up.right" : "play.fill")
                }
                .pressable()
                if item != nil {
                    CinematicCircleButton(systemImage: "arrow.up.right", help: String(localized: "library.open")) { openFromGrid(entry) }
                }
                if let quick = quickProgress(entry) {
                    CinematicCircleButton(systemImage: "plus", help: quick.title) { Task { await quick.run() } }
                }
                CinematicCircleButton(systemImage: "pencil", help: String(localized: "library.edit")) { editEntry(entry) }
            }
        }
    }

    /// The lists, then the kind, the service and the genres as menus, all in one line.
    private var wideControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            if isSearchingWall {
                WallSearchField(prompt: "library.search_library", text: $searchText)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, CinematicMetrics.margin)
            }
            #endif
            HStack(spacing: 10) {
                localListRow(margin: CinematicMetrics.margin)
                wideMenu(vm.mediaType.pillTitle, icon: vm.mediaType.pillIcon) {
                    ForEach(vm.source.mediaKinds, id: \.self) { kind in
                        Button { vm.selectMediaType(kind) } label: {
                            if kind == vm.mediaType { Label(kind.pillTitle, icon: "checkmark") } else { Text(kind.pillTitle) }
                        }
                    }
                }
                if LibrarySourceSwitcher.sources(anilist: anilistAuth.isLoggedIn, mal: malAuth.isLoggedIn, simkl: simklAuth.isLoggedIn).count > 1 {
                    wideMenu(sourceName, icon: "books.vertical.fill") {
                        LibrarySourceSwitcher(selected: vm.source, isMenu: true) { vm.selectSource($0) }
                    }
                }
                if !availableGenres.isEmpty { genreFilterMenu() }
            }
            .padding(.trailing, CinematicMetrics.margin)
        }
    }

    private var sourceName: String {
        switch vm.source {
        case .local: return String(localized: "common.my_library")
        case .simkl: return "Simkl"
        case .provider(let type): return type.displayName
        }
    }

    private func wideMenu<Items: View>(_ title: String, icon: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            LibraryFilterLabel(systemImage: icon, text: title, isActive: false, collapsed: false)
        }
        .menuIndicator(.hidden)
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .fixedSize()
    }

    /// The title in this list watched last that has an episode to go on with.
    private func lastWatched(in entries: [LibraryEntry]) -> (entry: LibraryEntry, item: ContinueWatchingItem)? {
        for item in continueWatching.items.sorted(by: { $0.lastWatchedAt > $1.lastWatchedAt }) {
            if let entry = entries.first(where: { !$0.media.isManga && Self.isStopped(item, in: $0) }) { return (entry, item) }
        }
        return nil
    }

    private static func isStopped(_ item: ContinueWatchingItem, in entry: LibraryEntry) -> Bool {
        guard !item.streamUrl.isEmpty else { return false }
        switch entry.media.provider {
        case .anilist: return item.aniListID == entry.media.id
        case .mal: return item.malID == entry.media.id
        default: return false
        }
    }

    // MARK: - Poster wall

    private var usesWall: Bool {
        wallLayout && DetailLayoutSetting.usesFullScreen(enabled: fullScreenLayout, wide: fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    /// The wall on an iPad or a Mac.
    private var isWallWide: Bool {
        DetailLayoutSetting.usesCinematic(enabled: fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    /// A page to swipe to, as the row of tabs over the posters has them: a service's kinds, or My
    /// Library's lists.
    private enum WallPage: Hashable {
        case kind(MediaKind), all, status(MediaListStatus), collection(String)
    }

    private var wallPages: [WallPage] {
        // A search goes through all of them.
        if isSearchingWall || !searchText.isEmpty { return [shownWallPage] }
        guard vm.isLocal else { return vm.source.mediaKinds.map { .kind($0) } }
        return [.all] + orderedStatuses.map { .status($0) } + localLibrary.collections.map { .collection($0.name) }
    }

    private var shownWallPage: WallPage {
        guard vm.isLocal else { return .kind(vm.mediaType) }
        if vm.showsAll { return .all }
        return vm.selectedCustomList.map { .collection($0) } ?? .status(vm.selectedStatus)
    }

    private func show(_ page: WallPage) {
        switch page {
        case .kind(let kind): vm.selectMediaType(kind)
        case .all: vm.selectAll()
        case .status(let status): vm.selectStatus(status)
        case .collection(let name): vm.selectCustomList(name)
        }
    }

    /// The list a page shows, and of which kind.
    private func list(on page: WallPage) -> (place: LibraryListMemory.Place, kind: MediaKind) {
        switch page {
        case .kind(let kind): return (vm.place(for: kind), kind)
        case .all: return (.init(status: vm.selectedStatus, all: true), vm.mediaType)
        case .status(let status): return (.init(status: status), vm.mediaType)
        case .collection(let name): return (.init(status: vm.selectedStatus, customList: name), vm.mediaType)
        }
    }

    private var wall: some View {
        GeometryReader { geo in
            let size = CGSize(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
            SidewaysPager(ids: wallPages, selection: Binding(get: { shownWallPage }, set: { show($0) }), size: size) { wallPage($0, in: geo) }
                // The wall stops at an iPad's or a Mac's sidebar; its posters would be cut off under it.
                .ignoresSafeArea(edges: isWallWide ? .vertical : .all)
                .overlay(alignment: .top) { wallHeader(topInset: geo.safeAreaInsets.top) }
        }
        .background(ArtworkGround(imageURL: showsLibraryList ? displayedEntries.last?.media.coverImage.thumb ?? "" : ""))
        .environment(\.colorScheme, .dark)
        .environment(\.usesFullScreenStates, true)
    }

    private func wallPage(_ page: WallPage, in geo: GeometryProxy) -> some View {
        let isShown = page == shownWallPage
        let (place, kind) = list(on: page)
        let loaded = isShown ? nil : vm.preview(of: place, kind: kind)
        let entries = isShown ? (showsLibraryList ? displayedEntries : []) : arranged(loaded ?? [])
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                if !entries.isEmpty {
                    // One title fills the screen, on under the tab bar.
                    let covered = entries.count == 1 && simklSearchRequest == nil ? geo.safeAreaInsets.bottom : 0
                    PosterWall(items: entries, id: \.media.uniqueId, width: geo.size.width,
                               fillHeight: geo.safeAreaInsets.top + geo.size.height + covered,
                               isWide: isWallWide) { entry, size, isLead in
                        wallTile(entry, size: size, isLead: isLead, coveredHeight: covered, isShown: isShown)
                    }
                    .padding(.bottom, -covered)
                } else {
                    Group {
                        if isShown {
                            statusContent
                        } else if loaded == nil {
                            ProgressView()
                        } else {
                            ContentUnavailableView(emptyStateTitle, systemImage: emptyStateIcon, description:
                                Text(emptyStateDescription(kind: kind, listName: name(of: place, kind: kind))))
                        }
                    }
                        .frame(maxWidth: .infinity, minHeight: geo.safeAreaInsets.top + geo.size.height)
                }
                if let request = simklSearchRequest {
                    Button { simklSearch = request } label: {
                        Label("library.search_simkl_for \(request.query)", icon: "magnifyingglass")
                            .frame(minHeight: 44)
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.bottom, geo.safeAreaInsets.bottom + 2)
            .reportsScrolled(past: 220, to: $scrolledWalls.contains(page))
        }
        .hideScrollEdgeEffect()
        .gooeyRefreshable { await refreshLibrary() }
        // Another list, or a search's results, starts from its top.
        .id("\(vm.source)-\(kind)-\(name(of: place, kind: kind))-\(searchText.isEmpty)")
        .background(ArtworkGround(imageURL: entries.last?.media.coverImage.thumb ?? ""))
    }

    /// Under the bar's list name and buttons: the kinds as words, or the search field.
    private func wallHeader(topInset: CGFloat) -> some View {
        VStack(spacing: 4) {
            if isSearchingWall {
                WallSearchField(prompt: "library.search_library", text: $searchText)
            } else {
                HStack(spacing: 24) {
                    #if os(macOS)
                    // The iPad has it in its bar.
                    wallListMenu
                    #endif
                    ForEach(vm.source.mediaKinds, id: \.self) { kind in
                        WallKindButton(title: kind.pillTitle, isSelected: vm.mediaType == kind) { vm.selectMediaType(kind) }
                    }
                    Spacer(minLength: 0)
                }
            }
            // A search looks through all of them.
            if vm.isLocal, !isSearchingWall {
                localListRow(margin: FullScreenMetrics.margin)
                    .padding(.horizontal, -FullScreenMetrics.margin)
            }
        }
        .padding(.horizontal, FullScreenMetrics.margin)
        .wallHeaderShade(topInset: topInset, isScrolled: scrolledWalls.contains(shownWallPage))
    }

    private func wallTile(_ entry: LibraryEntry, size: CGSize, isLead: Bool, coveredHeight: CGFloat, isShown: Bool) -> some View {
        let card = LibraryGridCard(entry: entry, scoreFormat: scoreFormat(for: entry))
        let resumable = isLead && !entry.media.isManga ? resumeItem(for: entry) : nil
        return Button { openFromGrid(entry) } label: {
            PosterWallTile(title: entry.media.title.displayTitle,
                           imageURL: entry.media.coverImage.extraLarge ?? entry.media.coverImage.large ?? "",
                           tvdbID: entry.media.usesTVDBArtwork ? (entry.media.id, entry.media.provider) : nil,
                           isWide: isWallWide, media: entry.media,
                           size: size, isLead: isLead, progressText: card.progressText,
                           fraction: card.fraction, coveredHeight: coveredHeight, startsPage: isLead,
                           hasPlayButton: resumable != nil)
        }
        .buttonStyle(FullScreenPageStyle())
        .accessibilityLabel(Text(verbatim: "\(entry.media.title.displayTitle), \(card.progressText)"))
        .wallPlayButton(coveredHeight: coveredHeight,
                        action: resumable.map { item in { ContinueWatchingResume.resume(item) } })
        .overlay(alignment: .topTrailing) {
            // The large one's corner is under the bar.
            if !isLead { NewEpisodesBadge(entry: entry).padding(10) }
        }
        .zoomSource(entry.id, in: isShown ? sheetZoom : besideZoom, cornerRadius: 0)
        .contextMenu { entryMenu(entry) }
    }

    /// The saved episode to go on with, when it has a stream to play.
    private func resumeItem(for entry: LibraryEntry) -> ContinueWatchingItem? {
        continueWatching.items.first { Self.isStopped($0, in: entry) }
    }

    /// The bar's left side: the list on screen, which opens the choice of lists.
    private var wallListMenu: some View {
        WallListMenu(name: listName) { statusMenuContent }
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

    /// Everything the rows' header has that the wall's bar has no room for.
    private var wallOptionsMenu: some View {
        Menu {
            LibrarySourceSwitcher(selected: vm.source, isMenu: true) { vm.selectSource($0) }
            if !availableGenres.isEmpty {
                Menu("library.genres") { genreMenuContent }
            }
            Menu("common.sort_by") { sortMenuContent }
            Section {
                if isActiveProviderAuthenticated {
                    if activeProviderType == .anilist {
                        Button {
                            anilistAuth.unreadNotificationCount = 0
                            showNotifications = true
                        } label: { Label("profile.notifications", icon: "bell") }
                    }
                    // There is no Simkl profile.
                    if activeProviderType != .simkl {
                        Button { showProfile = true } label: { Label("common.profile", icon: "person.circle") }
                    }
                } else {
                    Menu("library.sign_in") { signInMenuItems }
                }
            }
        } label: {
            IconView("slider.horizontal.3")
                .font(.system(size: 17, weight: .semibold))
                .notificationBadge(count: activeProviderType == .anilist ? anilistAuth.unreadNotificationCount : 0)
        }
        .accessibilityLabel("player.more_settings")
    }
    #endif

    /// What holding a poster offers.
    @ViewBuilder
    private func entryMenu(_ entry: LibraryEntry) -> some View {
        FullTitleMenuItems(entry.media.title.displayTitle)
        Button { openFromGrid(entry) } label: { Label("library.open", icon: "arrow.up.right") }
        Button { editEntry(entry) } label: { Label("library.edit", icon: "pencil") }
        if let quick = quickProgress(entry) {
            Button { Task { await quick.run() } } label: { Label(quick.title, icon: quick.icon) }
        }
        if vm.isOnDevice(entry) { localEntryMenu(entry) }
    }

    @ViewBuilder
    private func localEntryMenu(_ entry: LibraryEntry) -> some View {
        Menu {
            ForEach(orderedStatuses.filter { $0 != entry.status }) { status in
                Button(status.displayName(for: vm.mediaType)) {
                    Task {
                        // Completed fills in the episodes, as it does on the edit page.
                        let progress = status == .completed ? entry.media.episodes ?? entry.progress : entry.progress
                        await vm.update(entry: entry, status: status, progress: progress,
                                        score: entry.displayScore(in: scoreFormat(for: entry)))
                    }
                }
            }
        } label: { Label("library.move_to", icon: "tray") }
        Menu {
            ForEach(localLibrary.collections) { collection in
                let isMember = collection.mediaUniqueIds.contains(entry.media.uniqueId)
                Button {
                    localLibrary.setMembership(uniqueId: entry.media.uniqueId, media: entry.media,
                                               inCollection: collection.id, member: !isMember)
                } label: {
                    HStack {
                        Text(collection.name)
                        if isMember { IconView("checkmark") }
                    }
                }
            }
            Button { startNewCollection(for: entry) } label: { Label("library.new_collection", icon: "plus") }
        } label: { Label("library.add_to_collection", icon: "folder") }
        Button(role: .destructive) { removingEntry = entry } label: {
            Label("library.remove_from_library", icon: "bookmark.slash")
        }
    }

    /// What tapping the title's row does, for a grid card.
    private func openFromGrid(_ entry: LibraryEntry) {
        if entry.media.isManga {
            openManga(entry)
        } else if let source = entry.localSource, source.kind == .localFile {
            resumeLocalFile(source)
        } else {
            gridDestination = entry
            gridLinkActive = true
        }
    }

    private func editEntry(_ entry: LibraryEntry) {
        if case .provider = vm.source, !vm.isOnDevice(entry), anilistAuth.isLoggedIn, malAuth.isLoggedIn, !dualSync {
            pendingEntry = entry
            showProviderPicker = true
        } else {
            selectedEntry = entry
        }
    }

    /// What shows in place of the entries while loading, after an error, or when the list is empty.
    @ViewBuilder
    private var statusContent: some View {
        if vm.isLoading {
            ProgressView()
        } else if let error = vm.error {
            ContentUnavailableView {
                Label("common.couldnt_load", icon: "wifi.slash")
            } description: {
                Text(error)
            } actions: {
                Button("common.retry") { Task { await vm.refresh() } }
            }
        } else {
            ContentUnavailableView(
                emptyStateTitle,
                systemImage: emptyStateIcon,
                description: Text(emptyStateDescription)
            )
        }
    }

    // MARK: - Library content

    #if !os(iOS)
    /// The old look of a Mac: the switchers over the grid or the rows.
    @ViewBuilder private var classicContent: some View {
        LibrarySourceSwitcher(selected: vm.source) { vm.selectSource($0) }
        mediaTypeSegment
            .padding(.horizontal, 16)
            .padding(.top, 6)
        // Combined row: Status on left, Genres on right
        filterCapsuleRow
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        if vm.isLoading || vm.error != nil || displayedEntries.isEmpty {
            statusContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let request = simklSearchRequest {
                Button("library.search_simkl_for \(request.query)") { simklSearch = request }
                    .padding(.bottom, 16)
            }
        } else {
            entriesList
        }
    }
    #endif

    private var libraryContentBase: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            // One List (or, laid out as a grid, one scroll view) in every state, the header rows
            // included — see `entriesList`.
            if usesWide {
                wide
            } else if usesWall {
                wall
            } else if gridLayout {
                gridScroll
            } else {
                entriesList
            }
            #elseif os(macOS)
            if usesWide { wide } else if usesWall { wall } else { classicContent }
            #else
            classicContent
            #endif
        }
        // Manga rows open from code: module-source rows straight to their page, provider-synced
        // rows to the AniList-backed page, which resolves a module itself and keeps the
        // AniList metadata and relations.
        .navigationDestinationCompat(isPresented: $mangaLinkActive) {
            if let item = pendingMangaItem { MangaDetailView(item: item, moduleId: pendingMangaModuleId) }
        }
        .navigationDestinationCompat(isPresented: $aniListMangaLinkActive) {
            if let m = pendingAniListMangaMedia { AniListMangaDetailView(mediaId: m.id, preloadedMedia: m) }
        }
        .navigationDestinationCompat(isPresented: $showNotifications) {
            NotificationsView(vm: profileVM)
        }
        // A page like Notifications, not a sheet: the profile's tabs and feeds want the room.
        .navigationDestinationCompat(isPresented: $showProfile) {
            if activeProviderType == .mal, let uid = malAuth.userId {
                ProfileView(userId: uid, username: malAuth.username ?? String(localized: "common.profile"),
                            avatarURL: malAuth.avatarURL, isPushed: true)
            } else if let uid = anilistAuth.userId, let username = anilistAuth.username {
                ProfileView(userId: uid, username: username, avatarURL: anilistAuth.avatarURL, isPushed: true)
            } else {
                profileUnavailable
            }
        }
        .navigationDestinationCompat(isPresented: $gridLinkActive) {
            if let entry = gridDestination { rowDestination(entry) }
        }
        #if os(iOS)
        .toolbarZoomSource("sort", in: sheetZoom, placement: .topBarLeading, isBare: usesWall) {
            if usesWall { wallListMenu } else { sortMenu }
        }
        .toolbarZoomSource("account", in: sheetZoom, placement: .topBarTrailing) {
            if usesWall {
                HStack(spacing: 18) {
                    wallSearchButton
                    wallOptionsMenu
                }
                .padding(.horizontal, 6)
            } else {
                HStack(spacing: 14) {
                    if usesWide { wallSearchButton }
                    accountToolbarItem
                }
            }
        }
        #else
        #if os(macOS)
        // The service and the genres, which the wall has no room for, are in there with the order.
        .toolbarZoomSource("sort", in: sheetZoom, placement: .automatic) {
            if usesWall { wallOptionsMenu } else { sortMenu }
        }
        #else
        .toolbarZoomSource("sort", in: sheetZoom, placement: .automatic) { sortMenu }
        #endif
        .toolbarZoomSource("account", in: sheetZoom, placement: .automatic) { accountToolbarItem }
        #endif
        .task { await vm.autoRefreshIfNeeded() }
        .onChangeOf(includesMyLibrary) { _ in vm.includeMyLibraryChanged() }
        .task(id: vm.entries.map(\.media.uniqueId)) { await newEpisodes.observe(vm.entries) }
        #if os(iOS)
        .onAppear {
            presentationWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }
            Task { await refreshUnreadCountIfNeeded() }
        }
        #endif
        .onChangeOf(anilistAuth.isLoggedIn) { newValue in
            if newValue { vm.selectSource(.provider(.anilist)) } else if !malAuth.isLoggedIn, case .provider = vm.source { vm.selectSource(sourceAfterSignOut) }
        }
        .onChangeOf(malAuth.isLoggedIn) { newValue in
            if newValue { vm.selectSource(.provider(.mal)) } else if !anilistAuth.isLoggedIn, case .provider = vm.source { vm.selectSource(sourceAfterSignOut) }
        }
        .onChangeOf(simklAuth.isLoggedIn) { newValue in
            // Signing in adds Simkl's pill without taking over the Library — it's a tracker.
            if !newValue, vm.source == .simkl { vm.selectSource(sourceAfterSignOut) }
        }
        .onChangeOf(providerManager.fallbackActive) {
            // The Simkl list doesn't come through the provider chain, and reloading it for this
            // would spend a Simkl request.
            guard vm.source != .simkl else { return }
            Task { await vm.refresh() }
        }
        #if os(iOS)
        .modifier(LibraryBarStyle(isWall: usesWall || usesWide, searchText: $searchText))
        #elseif os(macOS)
        .navigationTitle("common.library")
        .modifier(DarkBars(isActive: usesWide || usesWall))
        // The window toolbar's field filters the library (see `MacToolbarSearch`).
        .modifier(MacToolbarFilter(text: $searchText))
        #else
        .navigationTitle("common.library")
        .searchable(text: $searchText, prompt: String(localized: "library.search_library"))
        #endif
    }

    private var libraryContent: some View {
        libraryContentBase
        .adaptiveSheet(item: $selectedEntry) { entry in
            Group {
                if let kind = entry.media.simklTitleKind {
                    SimklTitleEditSheet(entry: entry, kind: kind) { Task { await vm.load() } }
                } else {
                    LibraryEntryEditSheet(
                        entry: entry,
                        media: entry.media,
                        scoreFormatOverride: vm.isOnDevice(entry) ? localScoreFormat : nil,
                        onSave: { status, progress, score in
                            let onDevice = vm.isOnDevice(entry)
                            let onSimkl = vm.source == .simkl && !onDevice
                            if status == .completed, vm.mediaType != .manga {
                                ContinueWatchingManager.shared.markCompleted(
                                    aniListID: entry.media.id, mediaTitle: entry.media.title.searchTitle,
                                    episodes: max(progress, entry.media.episodes ?? 0)
                                )
                            }
                            Task {
                                await vm.update(entry: entry, status: status, progress: progress, score: score)
                                if onSimkl {
                                    await SimklLibraryMirror.edit(entry, status: status, progress: progress, score: score)
                                } else if !onDevice && vm.mediaType != .manga {
                                    // The other services' ids for this title, with the user's tracking links applied.
                                    let linked = await TrackingLinkResolver.resolve(
                                        aniListID: activeProviderType == .anilist ? entry.media.id : nil,
                                        malID: activeProviderType == .mal ? entry.media.id : entry.media.idMal,
                                        moduleKey: nil)
                                    if dualSync && anilistAuth.isLoggedIn && malAuth.isLoggedIn {
                                        if activeProviderType == .anilist, let idMal = linked.mal {
                                            try? await MALProvider.shared.updateEntry(mediaId: idMal, status: status, progress: progress, score: score)
                                        } else if activeProviderType == .mal, let aniListId = linked.anilist {
                                            try? await AniListProvider.shared.updateEntry(mediaId: aniListId, status: status, progress: progress, score: score)
                                        }
                                    }
                                    let editedOn: LibrarySide = activeProviderType == .mal ? .mal : .anilist
                                    await SimklEditMirror.edit(
                                        malId: linked.mal, anilistId: linked.anilist, simklId: linked.simkl,
                                        editedOn: editedOn, status: status, progress: progress, score: score,
                                        format: scoreFormat, title: entry.media.title.displayTitle)
                                }
                            }
                        },
                        onDelete: {
                            let onDevice = vm.isOnDevice(entry)
                            let onSimkl = vm.source == .simkl && !onDevice
                            Task {
                                await vm.delete(entry: entry)
                                if onSimkl {
                                    await SimklLibraryMirror.delete(entry)
                                } else if !onDevice && vm.mediaType != .manga {
                                    let linked = await TrackingLinkResolver.resolve(
                                        aniListID: activeProviderType == .anilist ? entry.media.id : nil,
                                        malID: activeProviderType == .mal ? entry.media.id : entry.media.idMal,
                                        moduleKey: nil)
                                    if dualSync && anilistAuth.isLoggedIn && malAuth.isLoggedIn {
                                        if activeProviderType == .anilist, let idMal = linked.mal {
                                            try? await MALProvider.shared.deleteEntry(entryId: idMal)
                                        } else if activeProviderType == .mal, let aniListId = linked.anilist,
                                                  let aniListEntry = try? await AniListProvider.shared.fetchEntry(mediaId: aniListId) {
                                            try? await AniListProvider.shared.deleteEntry(entryId: aniListEntry.id)
                                        }
                                    }
                                    let editedOn: LibrarySide = activeProviderType == .mal ? .mal : .anilist
                                    await SimklEditMirror.delete(
                                        malId: linked.mal, anilistId: linked.anilist, simklId: linked.simkl, editedOn: editedOn)
                                }
                            }
                        }
                    )
                }
            }
            .zoomingOut(of: entry.id, in: sheetZoom)
        }
        .adaptiveSheet(item: $simklSearch) { request in
            SimklSearchSheet(kind: request.kind, query: request.query) { Task { await vm.load() } }
        }
        .confirmationDialog("library.edit_on_which_service", isPresented: $showProviderPicker, titleVisibility: .visible) {
            Button("detail.edit_on_anilist") {
                guard let entry = pendingEntry else { return }
                if activeProviderType == .anilist {
                    selectedEntry = entry
                } else {
                    isLoadingOtherEntry = true
                    Task {
                        if let aniListId = await IDMappingService.shared.anilistId(forMALId: entry.media.id) {
                            let fetched = try? await AniListProvider.shared.fetchEntry(mediaId: aniListId)
                            let aniListMedia = Media(
                                id: aniListId, idMal: entry.media.id, provider: .anilist,
                                title: entry.media.title, coverImage: entry.media.coverImage,
                                bannerImage: nil, description: nil, episodes: entry.media.episodes,
                                status: nil, averageScore: nil, genres: nil,
                                season: nil, seasonYear: nil, nextAiringEpisode: nil,
                                relations: nil, type: nil, format: nil
                            )
                            otherEntry = fetched
                            otherMedia = aniListMedia
                            showOtherSheet = true
                        }
                        isLoadingOtherEntry = false
                    }
                }
            }
            Button("detail.edit_on_myanimelist") {
                guard let entry = pendingEntry else { return }
                if activeProviderType == .mal {
                    selectedEntry = entry
                } else {
                    guard let idMal = entry.media.idMal else { return }
                    isLoadingOtherEntry = true
                    Task {
                        let fetched = try? await MALProvider.shared.fetchEntry(mediaId: idMal)
                        let malMedia = Media(
                            id: idMal, idMal: idMal, provider: .mal,
                            title: entry.media.title, coverImage: entry.media.coverImage,
                            bannerImage: nil, description: nil, episodes: entry.media.episodes,
                            status: nil, averageScore: nil, genres: nil,
                            season: nil, seasonYear: nil, nextAiringEpisode: nil,
                            relations: nil, type: nil, format: nil
                        )
                        otherEntry = fetched
                        otherMedia = malMedia
                        showOtherSheet = true
                        isLoadingOtherEntry = false
                    }
                }
            }
            Button("common.cancel", role: .cancel) { pendingEntry = nil }
        }
        .adaptiveSheet(isPresented: $showOtherSheet) {
            if let media = otherMedia {
                LibraryEntryEditSheet(
                    entry: otherEntry,
                    media: media,
                    onSave: { status, progress, score in
                        Task {
                            if media.provider == .mal {
                                try? await MALProvider.shared.updateEntry(mediaId: media.id, status: status, progress: progress, score: score)
                            } else {
                                try? await AniListProvider.shared.updateEntry(mediaId: media.id, status: status, progress: progress, score: score)
                            }
                        }
                    },
                    onDelete: otherEntry != nil ? {
                        Task {
                            if media.provider == .mal {
                                try? await MALProvider.shared.deleteEntry(entryId: media.id)
                            } else if let entry = otherEntry {
                                try? await AniListProvider.shared.deleteEntry(entryId: entry.id)
                            }
                        }
                        otherEntry = nil
                        showOtherSheet = false
                    } : nil
                )
                // From the row "Edit on which service?" was asked about.
                .zoomingOut(of: pendingEntry?.id ?? 0, in: sheetZoom)
            }
        }
        .adaptiveSheet(isPresented: $showManageCollections) {
            ManageCollectionsView()
                .zoomingOut(of: "sort", in: sheetZoom, fromToolbar: true)
        }
        .collectionEditorAlerts(collectionEditor)
        .alert("library.new_collection", isPresented: $showNewCollection) {
            TextField("common.name", text: $newCollectionName)
            Button("library.create") { createCollection() }
            Button("common.cancel", role: .cancel) {}
        }
        .alert("library.remove_from_library", isPresented: Binding(
            get: { removingEntry != nil },
            set: { if !$0 { removingEntry = nil } }
        ), presenting: removingEntry) { entry in
            Button("common.remove", role: .destructive) { Task { await vm.delete(entry: entry) } }
            Button("common.cancel", role: .cancel) {}
        } message: { entry in
            Text("library.this_will_remove_from_your \(entry.media.title.displayTitle)")
        }
    }
}

/// A Simkl search the user asked for from the Library's search bar.
private struct SimklSearchRequest: Identifiable {
    let query: String
    let kind: MediaKind
    var id: String { "\(kind.rawValue)|\(query)" }
}

extension MediaKind {
    fileprivate var pillTitle: String {
        switch self {
        case .anime: return String(localized: "common.anime")
        case .manga: return String(localized: "common.manga")
        case .tv:    return String(localized: "library.shows")
        case .movie: return String(localized: "library.movies")
        }
    }

    fileprivate var pillIcon: String {
        switch self {
        case .anime: return "tv"
        case .manga: return "book"
        case .tv:    return "play.tv"
        case .movie: return "film"
        }
    }

    /// "Add shows to Watching on Simkl."
    fileprivate var noun: String {
        switch self {
        case .anime: return "anime"
        case .manga: return "manga"
        case .tv:    return "shows"
        case .movie: return "movies"
        }
    }
}

// MARK: - Library row

/// A title in the Library's grid: its poster with score and a progress bar, its name and
/// where the viewer is below.
#if os(iOS)
/// The bar's title and search field, or over the poster wall a clear bar with white buttons.
private struct LibraryBarStyle: ViewModifier {
    let isWall: Bool
    @Binding var searchText: String

    func body(content: Content) -> some View {
        if isWall {
            content
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundHidden()
                .modifier(DarkBars(isActive: true))
        } else {
            content
                .navigationTitle("common.library")
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: String(localized: "library.search_library"))
        }
    }
}
#endif

private struct LibraryGridCard: View {
    let entry: LibraryEntry
    var scoreFormat: ScoreFormat = .point10Decimal

    var progressText: String {
        if let kind = entry.media.simklTitleKind {
            return kind == .movie ? SimklTitleLabels.movieLine(entry.media) : SimklTitleLabels.showProgress(entry)
        }
        let unit = entry.media.isManga ? String(localized: "common.ch") : String(localized: "downloads.ep")
        if let total = entry.media.episodes, total > 0 { return "\(unit) \(entry.progress) of \(total)" }
        return "\(unit) \(entry.progress)"
    }

    /// How far through, when the total's known and there's something to show.
    var fraction: Double? {
        guard entry.showsProgressBar, let total = entry.media.episodes, total > 0 else { return nil }
        return min(Double(entry.progress) / Double(total), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay(
                    ZStack {
                        CachedAsyncImage(urlString: entry.media.coverImage.thumb ?? "")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                        // Keeps the bar and the edit button readable on a light poster.
                        LinearGradient(stops: [.init(color: .clear, location: 0.6),
                                               .init(color: .black.opacity(0.6), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                )
                .overlay(alignment: .bottom) {
                    // Inside the poster's rounded corners, which cut a bar along the very edge
                    // short (263 of 272 looked full), and under the edit button.
                    if let fraction {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.25))
                                Capsule().fill(.white)
                                    .frame(width: max(geo.size.width * fraction, 3))
                            }
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 5)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if entry.score > 0 {
                        HStack(spacing: 2) {
                            if scoreFormat != .point3 {
                                IconView("star.fill").font(.system(size: 7))
                            }
                            scoreFormat.scoreText(for: entry.displayScore(in: scoreFormat))
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    NewEpisodesBadge(entry: entry).padding(6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)
            VStack(alignment: .leading, spacing: 2) {
                // Two lines' room whatever the title, so a row's cards line up below.
                ZStack(alignment: .topLeading) {
                    Text("library.a_na").hidden().accessibilityHidden(true)
                    CardTitle(entry.media.title.displayTitle)
                        .multilineTextAlignment(.leading)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .hiddenWithCardTitles()
                Text(progressText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// "+2" on a show you're watching with two aired episodes you haven't, and a red dot when
/// they came out since you last opened it.
private struct NewEpisodesBadge: View {
    let entry: LibraryEntry
    @ObservedObject private var tracker = NewEpisodeTracker.shared
    @AppStorage(NewEpisodeTracker.badgesKey) private var enabled = true

    var body: some View {
        let count = tracker.unwatched(entry)
        if enabled, count > 0 {
            let isNew = tracker.isNewSinceOpened(entry)
            Text("+\(count)")
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(AppTint.mark, in: Capsule())
                .overlay(alignment: .topTrailing) {
                    if isNew {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                            .offset(x: 3, y: -3)
                    }
                }
                .accessibilityLabel(isNew ? "\(count) new episodes, new since you last opened it"
                                          : "\(count) episodes to watch")
        }
    }
}

private struct LibraryRowView: View {
    let entry: LibraryEntry
    var scoreFormat: ScoreFormat = .point10Decimal
    var onEdit: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            // Cover image — AniListCardView style
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: 70)
                .overlay(
                    ZStack {
                        CachedAsyncImage(urlString: entry.media.coverImage.thumb ?? "")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()

                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.5),
                                .init(color: .black.opacity(0.75), location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                )
                .overlay(alignment: .topTrailing) {
                    if entry.score > 0 {
                        HStack(spacing: 2) {
                            if scoreFormat != .point3 {
                                IconView("star.fill").font(.system(size: 7))
                            }
                            scoreFormat.scoreText(for: entry.displayScore(in: scoreFormat))
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)

            // Info
            VStack(alignment: .leading, spacing: 5) {
                CardTitle(entry.media.title.displayTitle)
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 6) {
                    Text(progressLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    NewEpisodesBadge(entry: entry)
                }

                if entry.showsProgressBar, let total = entry.media.episodes, total > 0 {
                    ProgressView(value: min(Double(entry.progress), Double(total)), total: Double(total))
                        .appTint()
                        .scaleEffect(x: 1, y: 0.8, anchor: .center)
                        .frame(maxWidth: 180)
                }

                HStack(spacing: 8) {
                    if let avg = entry.media.averageScore {
                        HStack(spacing: 3) {
                            IconView("chart.bar.fill")
                                .font(.system(size: 9))
                            Text("\(avg)%")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(AppTint.mark)
                    }
                    if entry.score > 0 {
                        HStack(spacing: 3) {
                            if scoreFormat != .point3 {
                                IconView("star.fill")
                                    .font(.system(size: 9))
                            }
                            scoreFormat.scoreText(for: entry.displayScore(in: scoreFormat))
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.yellow)
                    }
                    if let ts = entry.updatedAt {
                        Text(Date(timeIntervalSince1970: TimeInterval(ts)).formatted(.relative(presentation: .named)))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                if let genres = entry.media.genres, !genres.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(genres.prefix(2), id: \.self) { g in
                            Text(g)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { onEdit() } label: {
                IconView("pencil.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
    }

    private var progressLabel: String {
        if let kind = entry.media.simklTitleKind {
            return kind == .movie ? SimklTitleLabels.movieLine(entry.media) : SimklTitleLabels.showProgress(entry)
        }
        if entry.media.isManga {
            if let total = entry.media.episodes {
                return "\(entry.progress) / \(total) ch"
            }
            return "\(entry.progress) ch read"
        }
        if let total = entry.media.episodes {
            return "\(entry.progress) / \(total) episodes"
        }
        return "\(entry.progress) episodes watched"
    }
}

#if os(macOS)
/// The library's filter from the window toolbar's search field, on macOS 15 and later where
/// that field replaced the page's own.
private struct MacToolbarFilter: ViewModifier {
    @Binding var text: String
    @ObservedObject private var toolbarSearch = MacToolbarSearch.shared

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onChangeOf(toolbarSearch.text) { text = $0 }
        } else {
            content.searchable(text: $text, prompt: String(localized: "library.search_library"))
        }
    }
}
#endif
