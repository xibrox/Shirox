import Combine
import Foundation

extension Notification.Name {
    static let remoteLibraryProgressDidPush = Notification.Name("remoteLibraryProgressDidPush")
}

@MainActor
final class LibraryViewModel: ObservableObject {
    @Published var entries: [LibraryEntry] = []
    @Published var isLoading = false
    @Published var error: String?
    @Published var selectedStatus: MediaListStatus = .current
    @Published var selectedCustomList: String?
    /// Everything in My Library, whatever its status. The accounts' lists don't have it.
    @Published private(set) var showsAll = false
    @Published var mediaType: MediaKind = .anime

    @Published var source: LibrarySource = .provider(.anilist)

    private var dataSource: LibraryDataSource {
        switch source {
        case .local:    return LocalLibraryDataSource()
        case .provider: return RemoteLibraryDataSource()
        case .simkl:    return SimklLibraryDataSource(kind: mediaType)
        }
    }

    var isLocal: Bool { if case .local = source { return true }; return false }

    /// Sorted unique custom list names from the full library
    @Published var customListNames: [String] = []

    /// The service's entries in every list, or My Library's.
    private(set) var allEntries: [LibraryEntry] = []

    /// Beside a service's list, the My Library titles it doesn't have, so nobody has to switch
    /// between the two to find something (requested).
    nonisolated static let includesMyLibraryKey = "libraryIncludesMyLibrary"
    private var onDevice: [LibraryEntry] = []
    private var onDeviceIDs: Set<String> = []

    /// Known to AniList or MyAnimeList. A module's title that was never matched to either, and a
    /// show or movie from Simkl, don't belong in their lists; a search still finds them.
    nonisolated static func isTracked(_ media: Media) -> Bool {
        media.provider == .anilist || media.provider == .mal
    }

    /// What a search looks through: every list, whichever is on screen.
    var searchable: [LibraryEntry] { allEntries + onDevice }

    /// Saved in My Library rather than on the service whose list this is.
    func isOnDevice(_ entry: LibraryEntry) -> Bool {
        isLocal || onDeviceIDs.contains(entry.media.uniqueId)
    }

    /// The My Library entries of a kind that a service's list lacks: neither the same title by
    /// number, nor one of the same name (a module's titles have no number).
    nonisolated static func missing(from remote: [LibraryEntry], in local: [LibraryEntry], kind: MediaKind) -> [LibraryEntry] {
        guard kind == .anime || kind == .manga else { return [] }
        func malID(_ media: Media) -> Int? { media.provider == .mal ? media.id : media.idMal }
        func names(_ media: Media) -> [String] {
            [media.title.english, media.title.romaji].compactMap { $0?.lowercased() }.filter { !$0.isEmpty }
        }
        let ids = Set(remote.map(\.media.uniqueId))
        let malIDs = Set(remote.compactMap { malID($0.media) })
        let titles = Set(remote.flatMap { names($0.media) })
        return local.filter { entry in
            entry.media.isManga == (kind == .manga)
                && !ids.contains(entry.media.uniqueId)
                && !(malID(entry.media).map(malIDs.contains) ?? false)
                && titles.isDisjoint(with: names(entry.media))
        }
    }

    /// Shown again after "Include My Library" is switched.
    func includeMyLibraryChanged() { applyFilter() }

    /// One cached snapshot per (source, media-type) so switching back is instant instead of
    /// re-hitting the network every toggle. A background silent refresh keeps hits fresh.
    private struct CacheKey: Hashable {
        let source: LibrarySource
        let mediaType: MediaKind
    }
    private var cache: [CacheKey: [LibraryEntry]] = [:]
    private var cacheTimestamps: [CacheKey: Date] = [:]
    private let cacheStaleInterval: TimeInterval = 30
    private var currentKey: CacheKey { CacheKey(source: source, mediaType: mediaType) }

    private func isCacheStale(_ key: CacheKey) -> Bool {
        guard let ts = cacheTimestamps[key] else { return true }
        return Date().timeIntervalSince(ts) >= cacheStaleInterval
    }

    /// Monotonic token: only the most recently started `fetch` is allowed to publish its
    /// result. A slow load whose selection has since changed is discarded, so the visible
    /// list can never disagree with the selected source / media-type pill.
    private var loadGeneration = 0

    private var lastFetchedAt: Date?
    private let minAutoRefreshInterval: TimeInterval = 30
    private var cancellables = Set<AnyCancellable>()

    private static func isSignedIn(_ provider: ProviderType) -> Bool {
        switch provider {
        case .anilist: return AniListAuthManager.shared.isLoggedIn
        case .mal: return MALAuthManager.shared.isLoggedIn
        default: return false
        }
    }

    init() {
        // Logged-out users have no provider library, so start on the on-device source.
        // Setting this up front (rather than deferring to an .onAppear) keeps the Library's
        // searchable content present from the first render, so the search bar stays attached
        // to the navigation bar across push/pop.
        if !AniListAuthManager.shared.isLoggedIn && !MALAuthManager.shared.isLoggedIn {
            source = .local
        } else if let primary = ProviderManager.shared.primary?.providerType {
            // `source` must carry the *actual* active provider: anime routes through
            // `ProviderManager.primary`, manga fetches switch on `source`'s embedded type, and
            // the cache keys on it. A stale default (.anilist while MAL is primary) would fetch
            // one provider for anime and another for manga, and collide their cache snapshots.
            // But only one the user is signed into: signed into MyAnimeList alone, with AniList
            // still first in the order, the Library opened on AniList and said "Not logged in."
            // while Settings showed the MyAnimeList account.
            if Self.isSignedIn(primary) {
                source = .provider(primary)
            } else if let signedIn = ProviderManager.shared.orderedProviders
                .map(\.providerType).first(where: Self.isSignedIn) {
                source = .provider(signedIn)
            }
        }
        restoreList()

        // Cold start: show the last-saved list for the initial key instantly, before the first
        // network refresh. `autoRefreshIfNeeded` then refreshes silently (no spinner) and keeps
        // this data if the provider is rate-limited.
        if let hit = cachedSnapshot(for: currentKey) {
            allEntries = hit.entries
            cacheTimestamps[currentKey] = hit.syncedAt
            rebuildCustomListNames(from: hit.entries)
            applyFilter()
        }

        ProviderManager.shared.$orderedProviders
            .map { $0.first?.providerType }
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .sink { [weak self] providerType in
                // Keep `source` in lock-step with the active provider so switching providers
                // actually re-keys the cache and reloads the list (rather than early-returning
                // in `selectSource` because the nominal source didn't change).
                guard let self, let providerType, case .provider = self.source,
                      Self.isSignedIn(providerType) else { return }
                guard self.source != .provider(providerType) else { return }
                self.source = .provider(providerType)
                self.restoreList()
                self.switchKey()
            }
            .store(in: &cancellables)

        LocalLibraryManager.shared.$entries
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                // It publishes before the property changes, and both read the property.
                Task {
                    if self.isLocal { await self.load() } else if !self.isLoading { self.applyFilter() }
                }
            }
            .store(in: &cancellables)

        LocalLibraryManager.shared.$collections
            .dropFirst()
            // It publishes before the property changes, and the sink reads the property.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isLocal else { return }
                self.customListNames = LocalLibraryManager.shared.collections.map(\.name).sorted()
                self.dropMissingCustomList()
                self.applyFilter()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AniListEntryExtrasChange.notification)
            .compactMap { $0.object as? AniListEntryExtrasChange }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in self?.apply(change) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .remoteLibraryProgressDidPush)
            .sink { [weak self] _ in
                Task { @MainActor in
                    // Force the next auto-refresh to re-hit the network; switching keys still
                    // background-refreshes on its own, so stale snapshots self-heal.
                    self?.lastFetchedAt = nil
                }
            }
            .store(in: &cancellables)
    }

    func load() async {
        await fetch()
    }

    /// An AniList manga list entry, with a manga-tagged Media so `isManga` is reliable and the
    /// chapter total (episodes field) comes from `chapters`.
    nonisolated static func aniListMangaEntry(_ r: AniListRawEntry) -> LibraryEntry {
        let m = r.media
        let media = Media(
            id: m.id, idMal: m.idMal, provider: .anilist,
            title: MediaTitle(romaji: m.title.romaji, english: m.title.english, native: m.title.native),
            coverImage: MediaCoverImage(large: m.coverImage.large, extraLarge: m.coverImage.extraLarge),
            bannerImage: m.bannerImage, description: m.description, episodes: m.chapters,
            status: m.status, averageScore: m.averageScore, genres: m.genres,
            season: nil, seasonYear: nil, nextAiringEpisode: nil, relations: nil,
            type: "MANGA", format: m.format)
        return LibraryEntry(
            id: r.id, media: media,
            status: r.status, progress: r.progress, score: r.score,
            updatedAt: r.updatedAt, customListName: r.customListName,
            timesRewatched: r.repeat, isPrivate: r.isPrivate, notes: r.notes)
    }

    /// Privacy and notes are saved apart from `update`, so the lists held here hear of them now.
    private func apply(_ change: AniListEntryExtrasChange) {
        for i in allEntries.indices { change.apply(to: &allEntries[i]) }
        for (key, entries) in cache where key.source == .provider(.anilist) {
            cache[key] = entries.map { change.apply(to: $0) ?? $0 }
        }
        LibraryCacheStore.shared.apply(change)
        applyFilter()
    }

    func selectStatus(_ status: MediaListStatus) {
        selectedStatus = status
        selectedCustomList = nil
        showsAll = false
        rememberList()
        applyFilter()
    }

    func selectAll() {
        selectedCustomList = nil
        showsAll = true
        rememberList()
        applyFilter()
    }

    func isShowing(_ status: MediaListStatus) -> Bool {
        !showsAll && selectedCustomList == nil && selectedStatus == status
    }

    func selectCustomList(_ name: String?) {
        selectedCustomList = name
        showsAll = false
        rememberList()
        applyFilter()
    }

    /// Lands on the list last used for this source and type, or the type's default.
    private func restoreList() {
        let place = rememberedPlace(for: mediaType)
        selectedStatus = place.status
        selectedCustomList = place.customList
        showsAll = place.all == true
    }

    private func rememberList() {
        LibraryListMemory.save(LibraryListMemory.Place(status: selectedStatus, customList: selectedCustomList,
                                                       all: showsAll ? true : nil),
                               for: source, mediaType)
    }

    /// A remembered custom list that no longer exists falls back to its status list.
    private func dropMissingCustomList() {
        guard let list = selectedCustomList, !customListNames.contains(list) else { return }
        selectedCustomList = nil
        showsAll = isLocal
        rememberList()
    }

    func selectSource(_ source: LibrarySource) {
        // Selecting a provider makes it the active (primary) provider so `source`, the anime
        // fetch (which reads `ProviderManager.primary`) and the manga fetch (which switches on
        // `source`'s type) all agree. When this actually changes primary, the `$orderedProviders`
        // sink updates `source` and reloads; when it doesn't, we fall through and reload here.
        // My Library and Simkl select nothing — Simkl must never become the primary provider.
        if let type = source.providerToSelect {
            ProviderManager.shared.selectProvider(type)
        }
        guard self.source != source else { return }
        self.source = source
        // Simkl has no manga, and AniList and MyAnimeList no TV or movies: arriving on a kind the
        // new source lacks would ask it for a list it doesn't have.
        if !source.mediaKinds.contains(mediaType) { mediaType = .anime }
        restoreList()
        switchKey()
    }

    func selectMediaType(_ kind: MediaKind) {
        guard mediaType != kind else { return }
        mediaType = kind
        restoreList()
        switchKey()
    }

    /// Move the visible list to the newly selected (source, media-type). A cached snapshot is
    /// shown instantly and refreshed quietly in the background; otherwise the list clears and
    /// loads fresh. `fetch` guards against a stale request landing after another switch, so the
    /// pill and the list always agree.
    private func switchKey() {
        error = nil
        if let hit = cachedSnapshot(for: currentKey) {
            allEntries = hit.entries
            cache[currentKey] = hit.entries
            cacheTimestamps[currentKey] = hit.syncedAt
            isLoading = false   // we have content to show now; don't let an in-flight load's spinner linger
            rebuildCustomListNames(from: hit.entries)
            applyFilter()
            // Only re-hit the network if the snapshot is stale — avoids hammering the provider
            // (and its rate limit) when toggling back and forth between recently loaded keys.
            if isCacheStale(currentKey) {
                Task { await fetch(silent: true) }
            }
        } else {
            allEntries = []
            entries = []
            isLoading = true   // set synchronously so no empty-state flash before fetch runs
            Task { await fetch() }
        }
    }

    /// Best available snapshot for a key: the hot in-memory cache first, then the persisted
    /// on-disk snapshot (remote providers only). Nil when neither has data yet.
    private func cachedSnapshot(for key: CacheKey) -> (entries: [LibraryEntry], syncedAt: Date)? {
        if let entries = cache[key] {
            return (entries, cacheTimestamps[key] ?? .distantPast)
        }
        if case .provider(let type) = key.source,
           let snap = LibraryCacheStore.shared.snapshot(provider: type, mediaType: key.mediaType) {
            return (snap.entries, snap.syncedAt)
        }
        // `SimklLibraryService` keeps the Simkl list's snapshots under the same store, per kind.
        // Through the service, which turns down a copy saved before its current format.
        if key.source == .simkl,
           let entries = SimklLibraryService.shared.cachedLibrary(key.mediaType) {
            let syncedAt = LibraryCacheStore.shared.snapshot(provider: .simkl, mediaType: key.mediaType)?.syncedAt
            return (entries, syncedAt ?? .distantPast)
        }
        return nil
    }

    func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.fetch(userRequested: true) }
            group.addTask {
                // Sequential: both sync funcs mutate the same CW store across await points.
                await ContinueWatchingManager.shared.syncWithAniList()
                await ContinueWatchingManager.shared.syncWithMAL()
                await MainActor.run { LocalLibraryManager.shared.syncFromContinueWatching() }
            }
        }
    }

    func update(entry: LibraryEntry, status: MediaListStatus, progress: Int, score: Double) async {
        if !isLocal, isOnDevice(entry) {
            LocalLibraryManager.shared.upsert(media: entry.media, status: status, progress: progress, score: score)
            return
        }
        if let index = allEntries.firstIndex(where: { $0.media.uniqueId == entry.media.uniqueId }) {
            allEntries[index].status = status
            allEntries[index].progress = progress
            allEntries[index].score = score
            cache[currentKey] = allEntries   // keep the optimistic edit across key switches
            applyFilter()
        }
        do {
            if mediaType == .manga, case .provider(let type) = source {
                switch type {
                case .anilist:
                    try await AniListLibraryService.shared.updateEntry(
                        mediaId: entry.media.id, status: status, progress: progress, score: score, type: .manga)
                case .mal:
                    try await MALMangaLibraryService.shared.updateEntry(
                        malId: entry.media.id, status: status, progress: progress, score: score)
                default: break
                }
            } else {
                try await dataSource.updateEntry(media: entry.media, status: status,
                                                  progress: progress, score: score)
            }
        } catch {
            self.error = error.localizedDescription
            cache[currentKey] = nil   // drop the optimistic snapshot, resync from source
            await load()
        }
    }

    func delete(entry: LibraryEntry) async {
        if !isLocal, isOnDevice(entry) {
            LocalLibraryManager.shared.remove(uniqueId: entry.media.uniqueId)
            return
        }
        allEntries.removeAll { $0.media.uniqueId == entry.media.uniqueId }
        cache[currentKey] = allEntries   // keep the optimistic removal across key switches
        applyFilter()
        do {
            if mediaType == .manga, case .provider(let type) = source {
                switch type {
                case .anilist: try await AniListLibraryService.shared.deleteEntry(entryId: entry.id)
                case .mal:     try await MALMangaLibraryService.shared.deleteEntry(malId: entry.media.id)
                default: break
                }
            } else {
                try await dataSource.deleteEntry(entry)
            }
        } catch {
            self.error = error.localizedDescription
            cache[currentKey] = nil   // drop the optimistic snapshot, resync from source
            await load()
        }
    }

    func autoRefreshIfNeeded() async {
        if let last = lastFetchedAt, Date().timeIntervalSince(last) < minAutoRefreshInterval {
            return
        }
        let silent = !allEntries.isEmpty
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.fetch(silent: silent) }
            group.addTask {
                // Sequential: both sync funcs mutate the same CW store across await points.
                await ContinueWatchingManager.shared.syncWithAniList()
                await ContinueWatchingManager.shared.syncWithMAL()
                await MainActor.run { LocalLibraryManager.shared.syncFromContinueWatching() }
            }
        }
    }

    // MARK: - Private

    private func fetch(silent: Bool = false, userRequested: Bool = false) async {
        // Claim this generation. `mediaType`, `source` and `currentKey` are read synchronously
        // here — before the first await — so they match the selection this fetch is loading.
        loadGeneration &+= 1
        let generation = loadGeneration
        let key = currentKey

        if allEntries.isEmpty && !silent { isLoading = true }
        if !silent { error = nil }
        do {
            let result: [LibraryEntry]
            if key.mediaType == .manga {
                result = try await fetchMangaLibrary()   // already provider-direct
            } else if case .provider(let type) = key.source {
                // Provider-direct: fetch the *selected* provider only, bypassing ProviderManager's
                // cross-provider fallback, so the AniList list is never served from MAL.
                result = try await fetchRemoteAnimeLibraryDirect(provider: type)
            } else if key.source == .simkl, userRequested {
                // Pull to refresh and Retry are the only times the Simkl list asks Simkl whether
                // anything changed; every other load shows its cached copy.
                result = try await SimklLibraryDataSource(kind: key.mediaType).checkForChanges()
            } else if key.source == .local {
                result = LocalLibraryManager.shared.entries.filter { !$0.media.isManga }
            } else {
                result = try await dataSource.fetchLibrary()   // Simkl's cached list
            }
            // A newer selection superseded this request while the network was in flight —
            // drop the stale result so the list never disagrees with the selected pill.
            guard generation == loadGeneration else { return }
            cache[key] = result
            cacheTimestamps[key] = Date()
            if case .provider(let type) = key.source {
                LibraryCacheStore.shared.save(entries: result, provider: type, mediaType: key.mediaType)
            }
            allEntries = result
            lastFetchedAt = Date()
            rebuildCustomListNames(from: result)
            applyFilter()
            Task { await PendingWriteQueue.shared.flush() }
        } catch {
            guard generation == loadGeneration else { return }
            if !silent { report(error, keepingList: key.source == .simkl && !allEntries.isEmpty) }
        }
        if generation == loadGeneration && !silent { isLoading = false }
    }

    /// Fetches the given provider's library directly, without ProviderManager's cross-provider
    /// fallback — a rate-limited AniList throws here (so the caller keeps the disk snapshot)
    /// instead of silently returning MAL's list.
    private func fetchRemoteAnimeLibraryDirect(provider: ProviderType) async throws -> [LibraryEntry] {
        guard let p = ProviderManager.shared.orderedProviders.first(where: { $0.providerType == provider }) else {
            throw ProviderError.unauthenticated
        }
        return try await p.fetchLibrary()
    }

    /// Shows a failed load. The Simkl list keeps its cached copy on screen — still right as of the
    /// last check — with the error over it: often the daily limit, which no retry clears before
    /// midnight US Eastern. Everything else shows the error in place of the list.
    private func report(_ error: Error, keepingList: Bool) {
        #if !os(tvOS)
        if keepingList {
            ToastManager.shared.show(message: error.localizedDescription, type: .error)
            return
        }
        #endif
        self.error = error.localizedDescription
    }

    /// Refreshes the custom-list-name menu from the freshly fetched entries (or the local
    /// collection store when on the local source), persisting remote names for cold starts.
    private func rebuildCustomListNames(from result: [LibraryEntry]) {
        if isLocal {
            customListNames = LocalLibraryManager.shared.collections.map(\.name).sorted()
        } else {
            var seen = Set<String>()
            customListNames = result.compactMap { $0.customListName }.filter { seen.insert($0).inserted }.sorted()
            UserDefaults.standard.set(customListNames, forKey: "libraryCustomListNames")
        }
        dropMissingCustomList()
    }

    /// Fetches the manga library for the current source. Local reads the on-device
    /// store (filtered to manga); AniList/MAL fetch their MANGA lists directly
    /// (read-only display path — no provider fallback machinery needed for v1).
    private func fetchMangaLibrary() async throws -> [LibraryEntry] {
        switch source {
        case .local:
            return LocalLibraryManager.shared.entries.filter { $0.media.isManga }
        case .simkl:
            return []   // anime only; the Manga pill is hidden on this source
        case .provider(let type):
            switch type {
            case .anilist:
                guard let userId = AniListAuthManager.shared.authenticatedUserId else { return [] }
                let raw = try await AniListLibraryService.shared.fetchAllLists(userId: userId, type: .manga)
                return raw.map(Self.aniListMangaEntry)
            case .mal:
                let entries = try await MALMangaLibraryService.shared.fetchLibrary()
                return entries.map { e in
                    let node = e.node
                    let media = Media(
                        id: node.id, idMal: node.id, provider: .mal,
                        title: MediaTitle(romaji: node.title, english: nil, native: nil),
                        coverImage: MediaCoverImage(large: node.main_picture?.medium, extraLarge: node.main_picture?.large),
                        bannerImage: nil, description: node.synopsis, episodes: node.num_chapters,
                        status: node.status, averageScore: node.mean.map { Int($0 * 10) },
                        genres: node.genres?.map { $0.name }, season: nil, seasonYear: nil,
                        nextAiringEpisode: nil, relations: nil, type: "MANGA", format: node.media_type)
                    return LibraryEntry(
                        id: node.id, media: media,
                        status: MALMangaLibraryService.shared.mapStatusFromMAL(e.list_status.status),
                        progress: e.list_status.num_chapters_read ?? 0,
                        score: Double(e.list_status.score ?? 0), updatedAt: nil,
                        customListName: nil, timesRewatched: e.list_status.num_times_reread)
                }
            default:
                return []
            }
        }
    }

    private func applyFilter() {
        let includes = UserDefaults.standard.object(forKey: Self.includesMyLibraryKey) as? Bool ?? true
        onDevice = isLocal || !includes ? []
            : Self.missing(from: allEntries, in: LocalLibraryManager.shared.entries, kind: mediaType)
        onDeviceIDs = Set(onDevice.map(\.media.uniqueId))
        entries = Self.entries(of: place(for: mediaType), in: allEntries, onDevice: onDevice, isLocal: isLocal)
    }

    static func entries(of place: LibraryListMemory.Place, in all: [LibraryEntry], onDevice: [LibraryEntry],
                        isLocal: Bool) -> [LibraryEntry] {
        if let listName = place.customList {
            guard isLocal else { return all.filter { $0.customListName == listName } }
            let uids = Set(LocalLibraryManager.shared.collections.first { $0.name == listName }?.mediaUniqueIds ?? [])
            return all.filter { uids.contains($0.media.uniqueId) }
        }
        if place.all == true { return all }
        return (all + onDevice.filter { isTracked($0.media) }).filter { $0.status == place.status && $0.customListName == nil }
    }

    // MARK: - The lists beside

    /// The list a kind is on: the one showing, or for another kind the one it opens on.
    func place(for kind: MediaKind) -> LibraryListMemory.Place {
        guard kind != mediaType else {
            return .init(status: selectedStatus, customList: selectedCustomList, all: showsAll)
        }
        return rememberedPlace(for: kind)
    }

    private func rememberedPlace(for kind: MediaKind) -> LibraryListMemory.Place {
        let place = LibraryListMemory.restorable(LibraryListMemory.load(for: source, kind), source: source, kind: kind)
        return .init(status: place?.status ?? LibrarySource.defaultStatus(for: kind), customList: place?.customList,
                     // A new save lands in Planning, so My Library opens on everything until a list is picked.
                     all: isLocal && (place.map { $0.all == true } ?? true))
    }

    /// What another list of this kind, or another kind, will show once it's swiped to; nil while
    /// that has never been loaded.
    func preview(of place: LibraryListMemory.Place, kind: MediaKind) -> [LibraryEntry]? {
        if kind == mediaType {
            guard !isLoading, error == nil else { return nil }
            return Self.entries(of: place, in: allEntries, onDevice: onDevice, isLocal: isLocal)
        }
        guard let all = cachedSnapshot(for: CacheKey(source: source, mediaType: kind))?.entries else { return nil }
        let includes = UserDefaults.standard.object(forKey: Self.includesMyLibraryKey) as? Bool ?? true
        let onDevice = isLocal || !includes ? [] : Self.missing(from: all, in: LocalLibraryManager.shared.entries, kind: kind)
        return Self.entries(of: place, in: all, onDevice: onDevice, isLocal: isLocal)
    }
}

// MARK: - New episodes

/// The library's new-episode badges: how many aired episodes of a show on air you're behind,
/// and whether more have aired since you last opened it.
@MainActor
final class NewEpisodeTracker: ObservableObject {
    static let shared = NewEpisodeTracker()

    /// The badges and the dot, on cards and rows.
    static let badgesKey = "libraryNewEpisodeBadges"
    /// The sort menu's "New Episodes First".
    static let firstKey = "libraryNewEpisodesFirst"
    private static let seenKey = "libraryNewEpisodeSeen"

    /// Aired counts asked of AniList for lists that don't carry them, by `Media.uniqueId`.
    @Published private var fetched: [String: Int] = [:]
    /// The aired count when each show was last opened (or first seen), by `Media.uniqueId`.
    @Published private var seen: [String: Int]
    private var lastFetch: [String: Date] = [:]
    private var fetching = false

    private init() {
        seen = UserDefaults.standard.dictionary(forKey: Self.seenKey) as? [String: Int] ?? [:]
    }

    /// After a profile switch: what the new profile saved, and nothing of the last one's.
    func reloadForProfileSwitch() {
        seen = UserDefaults.standard.dictionary(forKey: Self.seenKey) as? [String: Int] ?? [:]
        fetched = [:]
        lastFetch = [:]
    }

    /// Episodes out so far, for an anime that's on air; nil otherwise.
    func aired(_ entry: LibraryEntry) -> Int? {
        let media = entry.media
        guard !media.isManga, media.simklTitleKind == nil else { return nil }
        if let next = media.nextAiringEpisode?.episode { return next > 1 ? next - 1 : nil }
        return fetched[media.uniqueId]
    }

    /// Aired episodes past your progress, for a show you're watching; 0 when there are none.
    func unwatched(_ entry: LibraryEntry) -> Int {
        guard entry.status == .current || entry.status == .repeating, let aired = aired(entry) else { return 0 }
        return max(0, aired - entry.progress)
    }

    /// More episodes have aired since you last opened the show, and you haven't watched them.
    func isNewSinceOpened(_ entry: LibraryEntry) -> Bool {
        guard unwatched(entry) > 0, let aired = aired(entry), let last = seen[entry.media.uniqueId] else { return false }
        return aired > last
    }

    /// The show was opened: what's aired so far is no longer new.
    func markOpened(_ entry: LibraryEntry) {
        guard let aired = aired(entry), seen[entry.media.uniqueId] != aired else { return }
        seen[entry.media.uniqueId] = aired
        save()
    }

    /// Notes each show's aired count the first time it's seen, so nothing is "new" on first
    /// launch, and asks AniList for the counts a list doesn't carry.
    func observe(_ entries: [LibraryEntry]) async {
        recordFirstSightings(entries)
        guard !fetching else { return }
        let stale = Date().addingTimeInterval(-30 * 60)
        let wanted = entries.filter {
            ($0.status == .current || $0.status == .repeating) && !$0.media.isManga
                && $0.media.simklTitleKind == nil && $0.media.nextAiringEpisode == nil
                && (lastFetch[$0.media.uniqueId] ?? .distantPast) < stale
        }
        guard !wanted.isEmpty else { return }
        var byAniList: [Int: [String]] = [:]
        var byMal: [Int: [String]] = [:]
        for entry in wanted {
            let media = entry.media
            switch media.provider {
            case .anilist: byAniList[media.id, default: []].append(media.uniqueId)
            case .mal, .simkl: byMal[media.idMal ?? media.id, default: []].append(media.uniqueId)
            default:
                if let mal = media.idMal { byMal[mal, default: []].append(media.uniqueId) }
            }
        }
        fetching = true
        defer { fetching = false }
        let result = await AniListService.shared.airedEpisodes(aniListIDs: Array(byAniList.keys),
                                                               malIDs: Array(byMal.keys))
        let now = Date()
        var updated = fetched
        for entry in wanted { lastFetch[entry.media.uniqueId] = now; updated[entry.media.uniqueId] = nil }
        for (id, keys) in byAniList { if let count = result.byAniList[id] { keys.forEach { updated[$0] = count } } }
        for (id, keys) in byMal { if let count = result.byMal[id] { keys.forEach { updated[$0] = count } } }
        if updated != fetched { fetched = updated }
        recordFirstSightings(entries)
    }

    private func recordFirstSightings(_ entries: [LibraryEntry]) {
        var changed = false
        for entry in entries where seen[entry.media.uniqueId] == nil {
            guard let aired = aired(entry) else { continue }
            seen[entry.media.uniqueId] = aired
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        UserDefaults.standard.set(seen, forKey: Self.seenKey)
    }
}
