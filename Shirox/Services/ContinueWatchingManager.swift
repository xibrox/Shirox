import Combine
import Foundation

/// What a local Reset Progress holds back from the AniList and MyAnimeList syncs. They mark
/// episodes 1…progress watched for every show on the Watching list, so a reset of such a show
/// came straight back on the next sync — at launch, or as Home or the Library opened.
struct TrackerResetFloor: Codable, Equatable {
    /// The list's progress when the reset was first seen by a sync; nil until then. Progress past
    /// it means the show was watched further since, and the list is believed again.
    var baseline: Int?
    /// The episodes reset; nil for the whole show.
    var episodes: Set<Int>?

    /// A reset of `episodes` (nil: the whole show) on top of `existing`, if there's one.
    static func adding(_ episodes: Set<Int>?, to existing: TrackerResetFloor?) -> TrackerResetFloor {
        guard let existing else { return TrackerResetFloor(baseline: nil, episodes: episodes) }
        guard let current = existing.episodes, let episodes else {
            return TrackerResetFloor(baseline: existing.baseline, episodes: nil)
        }
        return TrackerResetFloor(baseline: existing.baseline, episodes: current.union(episodes))
    }

    /// What a sync does for a show at `progress` on the list.
    struct Plan: Equatable {
        /// Episodes to mark watched locally.
        let seed: [Int]
        /// The floor to keep; nil once it's lifted.
        let floor: TrackerResetFloor?
        /// Leave the show's Continue Watching card as the reset left it.
        let holdCard: Bool
    }

    static func plan(progress: Int, floor: TrackerResetFloor?) -> Plan {
        let all = progress > 0 ? Array(1...progress) : []
        guard var floor else { return Plan(seed: all, floor: nil, holdCard: false) }
        if floor.baseline == nil { floor.baseline = progress }
        if let baseline = floor.baseline, progress > baseline {
            return Plan(seed: all, floor: nil, holdCard: false)
        }
        guard let episodes = floor.episodes else { return Plan(seed: [], floor: floor, holdCard: true) }
        return Plan(seed: all.filter { !episodes.contains($0) }, floor: floor, holdCard: false)
    }
}

/// The write finishing an episode makes on Simkl.
struct SimklTrackWrite: Equatable {
    let status: MediaListStatus
    let progress: Int
}

@MainActor final class ContinueWatchingManager: ObservableObject {
    static let shared = ContinueWatchingManager()

    // MARK: - UserDefaults Keys

    private enum Keys {
        static let storage = "continueWatchingItems"
        static let watched = "watchedEpisodeKeys"
        static let watchedHrefs = "watchedEpisodeHrefKeys"
        static let dataVersion = "cwDataVersion"
        static let resetFloors = "trackerResetFloors"
        static let completedShows = "trackerCompletedShows"
    }

    // MARK: - Published Properties

    @Published private(set) var items: [ContinueWatchingItem] = []
    @Published private(set) var watchedKeys: Set<String> = []
    /// Show-namespaced markers ("ah:<id>:<href>" / "mh:<mid>:<title>:<href>") for episodes
    /// completed or marked in-app. Unlike `watchedKeys` these are season-unique (the href is),
    /// so they disambiguate flat multi-season lists where episode numbers repeat. Purely
    /// additive — reads still fall back to `watchedKeys` for shows without any marker.
    @Published private(set) var watchedHrefKeys: Set<String> = []
    /// The Completed shows by AniList id, with their number of episodes: all of them are watched.
    /// A mark for each would be tens of thousands on a long list, more than iCloud has room for.
    @Published private var completedShows: [Int: Int] = [:]
    /// Local resets the tracker syncs mustn't undo, by AniList id (see ``TrackerResetFloor``).
    private var resetFloors: [Int: TrackerResetFloor] = [:]

    // MARK: - Private Properties

    #if os(tvOS)
    /// An Apple TV app may keep only about a megabyte of settings.
    private let maxItems = 20
    #else
    private let maxItems = 100
    #endif
    /// How many keep every stream and subtitle they were found with. Later ones keep the stream
    /// playing, which is looked up again if it has expired.
    private static let fullItems = 20
    /// Internal rather than private so the backup section can stamp it into an export and
    /// refuse a file written under a different one.
    static let currentDataVersion = 2

    // MARK: - Init

    private init() {
        load()
        Task { await runLegacyDataMigration() }
    }

    // MARK: - Public API

    /// Upserts an item during active playback.
    /// At ≥ 90%: marks episode watched and queues the next one as a placeholder.
    /// Enforces the one-item-per-show invariant via removeAllShowItems.
    func save(_ item: ContinueWatchingItem) {
        Logger.shared.log("[CW] save called: ep=\(item.episodeNumber) streamUrl=\(item.streamUrl.isEmpty ? "placeholder" : "inprog") watched=\(item.watchedSeconds)/\(item.totalSeconds) title=\(item.mediaTitle)", type: "Debug")
        var newItems = items
        removeAllShowItems(for: item, in: &newItems)

        let watchedThreshold: Double = {
            guard UserDefaults.standard.object(forKey: "watchedPercentage") != nil else { return 0.9 }
            return UserDefaults.standard.double(forKey: "watchedPercentage") / 100.0
        }()
        if item.totalSeconds > 0 && item.watchedSeconds / item.totalSeconds >= watchedThreshold {
            if Self.isLocalFile(item) {
                // A single picked file has no "next episode" to queue. Drop the finished card
                // (newItems already removed the prior in-progress entry) and reclaim its copies.
                cleanupLocalImports(for: item)
                items = newItems
                persist()
                return
            }
            markWatched(item)
            let nextEp = item.episodeNumber + 1
            Logger.shared.log("[CW] save threshold crossed: ep=\(item.episodeNumber) isAiring=\(String(describing: item.isAiring)) totalEps=\(String(describing: item.totalEpisodes)) availableEps=\(String(describing: item.availableEpisodes)) title=\(item.mediaTitle)", type: "Debug")
            // makePlaceholder is the single source of truth for whether a next/caught-up slot
            // exists: it returns nil only for finished shows past their final episode. Airing
            // shows keep the placeholder, which renders as the "Caught up" card.
            let placeholder = makePlaceholder(
                episodeNumber: nextEp, from: item,
                aniListID: item.aniListID, moduleId: item.moduleId,
                mediaTitle: item.mediaTitle, imageUrl: nil,
                totalEpisodes: item.totalEpisodes,
                availableEpisodes: item.availableEpisodes,
                isAiring: item.isAiring,
                detailHref: item.detailHref
            )
            Logger.shared.log("[CW] placeholder for ep\(nextEp): \(placeholder == nil ? "nil (not created)" : "created")", type: "Debug")
            if let placeholder {
                newItems.insert(placeholder, at: 0)
                if newItems.count > maxItems { newItems = Array(newItems.prefix(maxItems)) }
            }
            items = newItems
            persist()
            Logger.shared.log("[CW] save done: items=\(items.map { "\($0.episodeNumber)\($0.streamUrl.isEmpty ? "P" : "I")" }.joined(separator: ",")) title=\(item.mediaTitle)", type: "Debug")
            return
        }

        Logger.shared.log("[CW] save inprog: ep=\(item.episodeNumber) watched=\(item.watchedSeconds)/\(item.totalSeconds) title=\(item.mediaTitle)", type: "Debug")
        newItems.insert(item, at: 0)
        if newItems.count > maxItems { newItems = Array(newItems.prefix(maxItems)) }
        items = newItems
        persist()
        Logger.shared.log("[CW] save done: items=\(items.map { "\($0.episodeNumber)\($0.streamUrl.isEmpty ? "P" : "I")" }.joined(separator: ",")) title=\(item.mediaTitle)", type: "Debug")
    }

    /// Removes an item by its id.
    func remove(_ item: ContinueWatchingItem) {
        items.removeAll { $0.id == item.id }
        cleanupLocalImports(for: item)
        persist()
    }

    /// Deletes the persistent local-file copies (video + up-front subtitle) owned by a
    /// discarded item. No-op for normal streams. Safe to call for an item that's being
    /// re-saved with the same import name — that path doesn't route through here.
    private func cleanupLocalImports(for item: ContinueWatchingItem) {
        if let name = item.localImportName { LocalPlaybackCoordinator.shared.removeImport(name: name) }
        if let sub = item.localSubtitleImportName { LocalPlaybackCoordinator.shared.removeImport(name: sub) }
    }

    /// Reclaims local-file copies no longer referenced by any Continue Watching item.
    /// Bounds imports storage to the active CW set; never deletes a still-resumable file.
    func pruneOrphanedLocalImports() {
        var referenced = Set<String>()
        for item in items {
            if let n = item.localImportName { referenced.insert(n) }
            if let s = item.localSubtitleImportName { referenced.insert(s) }
        }
        LocalPlaybackCoordinator.shared.pruneOrphanedImports(keeping: referenced)
    }

    /// Removes the watched marks and any CW item for a single episode, under every identity the
    /// title can be saved under: its AniList id and its module + title. A download keeps the
    /// AniList id while a stream from the module page may not, and the rows read either — so
    /// clearing only one left the episode showing as watched.
    func resetEpisodeProgress(aniListID: Int?, moduleId: String?, mediaTitle: String,
                              episodeNumber: Int, episodeHref: String? = nil) {
        spellOutCompleted(aniListID: aniListID)
        for identity in Self.identities(aniListID: aniListID, moduleId: moduleId) {
            if let key = Self.watchedKey(aniListID: identity.aniListID, moduleId: identity.moduleId,
                                         mediaTitle: mediaTitle, episodeNumber: episodeNumber) {
                watchedKeys.remove(key)
            }
            removeWatchedHref(aniListID: identity.aniListID, moduleId: identity.moduleId,
                              mediaTitle: mediaTitle, episodeHref: episodeHref)
        }
        items.removeAll {
            matchesAnyIdentity($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
            && $0.episodeNumber == episodeNumber
        }
        holdFromTrackerSync(aniListID: aniListID, episodes: [episodeNumber])
        persist()
    }

    /// Removes all watched marks and CW items for a single show, under every identity it can be
    /// saved under (see `resetEpisodeProgress`).
    func resetProgress(aniListID: Int?, moduleId: String?, mediaTitle: String) {
        if let aniListID { completedShows[aniListID] = nil }
        for identity in Self.identities(aniListID: aniListID, moduleId: moduleId) {
            if let prefix = Self.watchedPrefix(aniListID: identity.aniListID, moduleId: identity.moduleId,
                                               mediaTitle: mediaTitle) {
                watchedKeys = watchedKeys.filter { !$0.hasPrefix(prefix) }
            }
            if let hrefPrefix = Self.watchedHrefPrefix(aniListID: identity.aniListID, moduleId: identity.moduleId,
                                                       mediaTitle: mediaTitle) {
                watchedHrefKeys = watchedHrefKeys.filter { !$0.hasPrefix(hrefPrefix) }
            }
        }
        items.removeAll { matchesAnyIdentity($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle) }
        holdFromTrackerSync(aniListID: aniListID, episodes: nil)
        persist()
    }

    /// A show set to Completed: every episode is watched and nothing is left to continue.
    /// An older reset no longer counts.
    func markCompleted(aniListID: Int?, mediaTitle: String, episodes: Int) {
        resetProgress(aniListID: aniListID, moduleId: nil, mediaTitle: mediaTitle)
        guard let aniListID else { return }
        resetFloors[aniListID] = nil
        persistResetFloors()
        setCompleted([aniListID: episodes])
    }

    /// Takes over what a list says about its shows: the episodes of each Completed one, and 0 for
    /// one that isn't (any more). Episodes reset here since stay unwatched.
    private func setCompleted(_ shows: [Int: Int]) {
        var all = completedShows
        for (id, episodes) in shows {
            // The Watching list's own pass asks for its plan, with the real progress.
            guard episodes > 0 else { all[id] = nil; continue }
            let plan = trackerSyncPlan(aniListID: id, progress: episodes)
            if plan.floor == nil {
                all[id] = episodes
            } else {
                all[id] = nil
                watchedKeys.formUnion(plan.seed.map { "a:\(id):\($0)" })
            }
        }
        if all != completedShows { completedShows = all }
        persist()
    }

    /// Writes a Completed show's episodes out as single marks, so one of them can be taken away.
    private func spellOutCompleted(aniListID: Int?) {
        guard let aniListID, let episodes = completedShows.removeValue(forKey: aniListID) else { return }
        watchedKeys.formUnion((1...episodes).map { "a:\(aniListID):\($0)" })
    }

    /// Keeps the AniList and MyAnimeList syncs from marking reset episodes watched again (see
    /// ``TrackerResetFloor``). Only shows with an AniList id are synced, so only they need it.
    private func holdFromTrackerSync(aniListID: Int?, episodes: Set<Int>?) {
        guard let aniListID else { return }
        resetFloors[aniListID] = TrackerResetFloor.adding(episodes, to: resetFloors[aniListID])
        persistResetFloors()
    }

    /// The sync's plan for a show on the list at `progress`, keeping or lifting its floor.
    private func trackerSyncPlan(aniListID: Int?, progress: Int) -> TrackerResetFloor.Plan {
        guard let aniListID else { return TrackerResetFloor.plan(progress: progress, floor: nil) }
        let plan = TrackerResetFloor.plan(progress: progress, floor: resetFloors[aniListID])
        if plan.floor != resetFloors[aniListID] {
            resetFloors[aniListID] = plan.floor
            persistResetFloors()
        }
        return plan
    }

    private func persistResetFloors() {
        let stored = Dictionary(uniqueKeysWithValues: resetFloors.map { (String($0.key), $0.value) })
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Keys.resetFloors)
        }
    }

    /// The AniList identity and the module one, each on its own — the key builders prefer the
    /// AniList id when given both, so each has to be asked for separately.
    private static func identities(aniListID: Int?, moduleId: String?) -> [(aniListID: Int?, moduleId: String?)] {
        var result: [(aniListID: Int?, moduleId: String?)] = []
        if let aniListID { result.append((aniListID, nil)) }
        if let moduleId, !moduleId.isEmpty { result.append((nil, moduleId)) }
        return result
    }

    /// The prefix every watched mark of a show shares. Module titles are stored lowercased.
    private static func watchedPrefix(aniListID: Int?, moduleId: String?, mediaTitle: String) -> String? {
        if let aid = aniListID { return "a:\(aid):" }
        if let mid = moduleId, !mid.isEmpty {
            return "m:\(mid):\(mediaTitle.trimmingCharacters(in: .whitespaces).lowercased()):"
        }
        return nil
    }

    private func matchesAnyIdentity(_ item: ContinueWatchingItem,
                                    aniListID: Int?, moduleId: String?, mediaTitle: String) -> Bool {
        if let aniListID, item.aniListID == aniListID { return true }
        if let moduleId, !moduleId.isEmpty, item.moduleId == moduleId,
           item.mediaTitle.caseInsensitiveCompare(mediaTitle) == .orderedSame { return true }
        return false
    }

    /// Returns true if the show has any CW item or watched episode.
    func hasProgress(aniListID: Int?, moduleId: String?, mediaTitle: String) -> Bool {
        if items.contains(where: { matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle) }) {
            return true
        }
        if let aniListID, completedShows[aniListID] != nil { return true }
        guard let prefix = Self.watchedPrefix(aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
        else { return false }
        return watchedKeys.contains(where: { $0.hasPrefix(prefix) })
    }

    /// Clears all watched history and Continue Watching cards.
    func resetAllData() {
        items = []
        watchedKeys = []
        watchedHrefKeys = []
        UserDefaults.standard.removeObject(forKey: Keys.storage)
        UserDefaults.standard.removeObject(forKey: Keys.watched)
        UserDefaults.standard.removeObject(forKey: Keys.watchedHrefs)
        resetFloors = [:]
        UserDefaults.standard.removeObject(forKey: Keys.resetFloors)
        completedShows = [:]
        UserDefaults.standard.removeObject(forKey: Keys.completedShows)
        UserDefaults.standard.set(Self.currentDataVersion, forKey: Keys.dataVersion)
    }

    /// Syncs local Continue Watching with AniList's "Watching" list.
    func syncWithAniList() async {
        guard let userId = AniListAuthManager.shared.authenticatedUserId else { return }
        
        do {
            let library = try await AniListLibraryService.shared.fetchAllLists(userId: userId)
            let watching = library.filter { $0.status == .current || $0.status == .repeating }
            setCompleted(Dictionary(library.map { entry in
                (entry.media.id, entry.status == .completed ? max(entry.progress, entry.media.episodes ?? 0) : 0)
            }, uniquingKeysWith: max))
            
            var newItems = items
            
            for entry in watching {
                let media = entry.media
                let nextEp = entry.progress + 1

                // availableEpisodes = how many have aired (nextAiringEpisode.episode - 1 for airing shows)
                let availableEpisodes: Int? = media.nextAiringEpisode.map { $0.episode - 1 } ?? media.episodes
                let isAiring = media.status == "RELEASING"

                // Reconcile watched keys: mark all eps 1...progress as watched locally (highest wins),
                // but not ones reset here since.
                let plan = trackerSyncPlan(aniListID: media.id, progress: entry.progress)
                for ep in plan.seed {
                    if let key = Self.watchedKey(aniListID: media.id, moduleId: nil,
                                                 mediaTitle: media.title.displayTitle, episodeNumber: ep) {
                        watchedKeys.insert(key)
                    }
                }
                if plan.holdCard { continue }

                // User is caught up on all aired episodes: don't advance/create an "Up Next",
                // but refresh an existing card's availability so its "Caught up" label stays accurate.
                if let avail = availableEpisodes, nextEp > avail {
                    if let idx = newItems.firstIndex(where: { matchesShow($0, aniListID: media.id, moduleId: nil, mediaTitle: "") }) {
                        newItems[idx].availableEpisodes = avail
                        newItems[idx].isAiring = isAiring
                        if let updatedAt = entry.updatedAt { newItems[idx].aniListUpdatedAt = updatedAt }
                    }
                    continue
                }

                let existing = newItems.first { matchesShow($0, aniListID: media.id, moduleId: nil, mediaTitle: "") }

                // Update existing entry if AniList shows the user has watched further (e.g. on another device)
                if let existing, existing.streamUrl.isEmpty, nextEp > existing.episodeNumber {
                    newItems.removeAll { matchesShow($0, aniListID: media.id, moduleId: nil, mediaTitle: "") }
                    if let placeholder = makePlaceholder(
                        episodeNumber: nextEp,
                        from: existing,
                        aniListID: media.id,
                        moduleId: existing.moduleId,
                        mediaTitle: media.title.displayTitle,
                        imageUrl: media.coverImage.best ?? existing.imageUrl,
                        totalEpisodes: media.episodes ?? existing.totalEpisodes,
                        availableEpisodes: availableEpisodes,
                        isAiring: isAiring,
                        detailHref: existing.detailHref,
                        lastWatchedAt: existing.lastWatchedAt,
                        aniListUpdatedAt: entry.updatedAt
                    ) {
                        newItems.insert(placeholder, at: 0)
                    }
                } else if let existing, let updatedAt = entry.updatedAt {
                    // Refresh aniListUpdatedAt on existing items so sort order stays current
                    if let idx = newItems.firstIndex(where: { $0.id == existing.id }) {
                        newItems[idx].aniListUpdatedAt = updatedAt
                    }
                } else if existing == nil {
                    // No local entry — create a placeholder from AniList progress
                    if let placeholder = makePlaceholder(
                        episodeNumber: nextEp,
                        from: nil,
                        aniListID: media.id,
                        moduleId: nil,
                        mediaTitle: media.title.displayTitle,
                        imageUrl: media.coverImage.best,
                        totalEpisodes: media.episodes,
                        availableEpisodes: availableEpisodes,
                        isAiring: isAiring,
                        detailHref: nil,
                        lastWatchedAt: .distantPast,
                        aniListUpdatedAt: entry.updatedAt
                    ) {
                        newItems.append(placeholder)
                    }
                }
            }
            
            // Sort by date and keep unique
            items = Array(newItems.sorted(by: ContinueWatchingItem.comesBefore).prefix(maxItems))
            persist()
        } catch {
            // No internet → expected silent failure; anything else is worth logging.
            if !ProviderManager.isOfflineError(error) {
                Logger.shared.log("[CW] Sync failed: \(error.localizedDescription)", type: "Error")
            }
        }
    }

    /// Syncs local watched keys from MAL's watching/rewatching list.
    /// Highest wins: only inserts keys, never removes. Uses cached aniListID mapping
    /// to build keys compatible with `watchedKey` (which is keyed by aniListID, not malID).
    func syncWithMAL() async {
        guard MALAuthManager.shared.isLoggedIn else { return }
        do {
            let library = try await MALLibraryService.shared.fetchLibrary()
            let active = library.filter {
                $0.list_status.status == "watching" || $0.list_status.status == "rewatching"
            }
            // Only what's completed here: a show still on AniList's Watching list is that list's to say.
            setCompleted(Dictionary(library.compactMap { entry in
                guard entry.list_status.status == "completed",
                      let id = IDMappingService.shared.cachedAnilistId(forMALId: entry.node.id) else { return nil }
                let episodes = max(entry.list_status.num_episodes_watched ?? 0, entry.node.num_episodes ?? 0)
                return episodes > 0 ? (id, episodes) : nil
            }, uniquingKeysWith: max))
            var newItems = items
            for entry in active {
                let progress = entry.list_status.num_episodes_watched ?? 0
                guard progress > 0 else { continue }
                let aniListID = IDMappingService.shared.cachedAnilistId(forMALId: entry.node.id)

                // Seed watched keys (highest-wins, insert only), but not ones reset here since.
                let plan = trackerSyncPlan(aniListID: aniListID, progress: progress)
                for ep in plan.seed {
                    if let key = Self.watchedKey(aniListID: aniListID, moduleId: nil,
                                                 mediaTitle: entry.node.title, episodeNumber: ep) {
                        watchedKeys.insert(key)
                    }
                }
                if plan.holdCard { continue }

                // Advance an existing Continue Watching card if MAL shows further progress.
                // Matching needs a cached aniListID mapping; never moves a card backward.
                guard let aniListID,
                      let idx = newItems.firstIndex(where: {
                          matchesShow($0, aniListID: aniListID, moduleId: nil, mediaTitle: "")
                      }) else { continue }
                let existing = newItems[idx]
                let isAiring = entry.node.status == "currently_airing"
                let total = entry.node.num_episodes.flatMap { $0 > 0 ? $0 : nil }
                // MAL has no per-episode airing schedule. For airing shows, treat the watched
                // count as the conservative aired count (refined later on detail open); for
                // finished shows, the total is the cap.
                let availForCard: Int? = isAiring
                    ? max(progress, existing.availableEpisodes ?? 0)
                    : (total ?? existing.availableEpisodes ?? progress)
                let nextEp = progress + 1

                // Leave real in-progress items alone; only advance a placeholder that's behind MAL.
                guard existing.streamUrl.isEmpty, nextEp > existing.episodeNumber else {
                    newItems[idx].isAiring = isAiring
                    if let total { newItems[idx].totalEpisodes = max(total, existing.totalEpisodes ?? 0) }
                    if let availForCard { newItems[idx].availableEpisodes = availForCard }
                    continue
                }

                newItems.removeAll { matchesShow($0, aniListID: aniListID, moduleId: nil, mediaTitle: "") }
                if let placeholder = makePlaceholder(
                    episodeNumber: nextEp, from: existing,
                    aniListID: aniListID, moduleId: existing.moduleId,
                    mediaTitle: existing.mediaTitle.isEmpty ? entry.node.title : existing.mediaTitle,
                    imageUrl: entry.node.main_picture?.large ?? existing.imageUrl,
                    totalEpisodes: total ?? existing.totalEpisodes,
                    availableEpisodes: availForCard,
                    isAiring: isAiring,
                    detailHref: existing.detailHref
                ) {
                    newItems.insert(placeholder, at: 0)
                }
            }
            items = Array(newItems.sorted(by: ContinueWatchingItem.comesBefore).prefix(maxItems))
            persist()
        } catch {
            if !ProviderManager.isOfflineError(error) {
                Logger.shared.log("[CW] MAL sync failed: \(error.localizedDescription)", type: "Error")
            }
        }
    }

    /// Whether an episode row should render as watched, reconciling per-episode href markers
    /// (season-unique) with the legacy number-based watched keys.
    ///
    /// - watchedByHref: this exact episode (by its unique href) was completed/marked in-app.
    /// - watchedByNumber: the number-based watched key is set (remote sync, legacy items, or
    ///   a manual mark-as-watched).
    /// - showUsesHrefTracking: the show has at least one href marker — i.e. the user has
    ///   completed/marked an episode of it in-app.
    /// - numberIsAmbiguous: this episode's number repeats elsewhere in the show's list (a flat
    ///   multi-season list restarts numbering each season).
    ///
    /// An href marker is authoritative. Absent one, the number key is trusted — except when the
    /// show is href-tracked AND the number is ambiguous, where the key may belong to a different
    /// season's episode of the same number, so it's suppressed to stop the cross-season bleed.
    /// Shows with no in-app completion (showUsesHrefTracking == false) keep the legacy behavior
    /// unchanged. Pure, no side effects.
    nonisolated static func isEpisodeWatched(
        watchedByHref: Bool, watchedByNumber: Bool,
        showUsesHrefTracking: Bool, numberIsAmbiguous: Bool) -> Bool {
        if watchedByHref { return true }
        guard watchedByNumber else { return false }
        if !showUsesHrefTracking { return true }
        return !numberIsAmbiguous
    }

    /// Returns true if the episode has been watched to completion.
    func isWatched(aniListID: Int?, moduleId: String?, mediaTitle: String, episodeNumber: Int) -> Bool {
        guard let key = Self.watchedKey(aniListID: aniListID, moduleId: moduleId,
                                        mediaTitle: mediaTitle, episodeNumber: episodeNumber)
        else { return false }
        if let aniListID, episodeNumber >= 1, episodeNumber <= completedShows[aniListID] ?? 0 { return true }
        return watchedKeys.contains(key)
    }

    /// Marks a single episode as watched.
    /// Advances CW to "Up Next N+1" unless CW is already past ep N.
    func markWatched(aniListID: Int?, moduleId: String?, mediaTitle: String, episodeNumber: Int,
                     imageUrl: String? = nil, totalEpisodes: Int? = nil, availableEpisodes: Int? = nil,
                     isAiring: Bool? = nil, detailHref: String? = nil, episodeHref: String? = nil) {
        guard let key = Self.watchedKey(aniListID: aniListID, moduleId: moduleId,
                                        mediaTitle: mediaTitle, episodeNumber: episodeNumber)
        else { return }
        watchedKeys.insert(key)
        insertWatchedHref(aniListID: aniListID, moduleId: moduleId,
                          mediaTitle: mediaTitle, episodeHref: episodeHref)

        var arr = items
        let current = arr.first(where: {
            matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
        })

        // Leave CW alone if the placeholder is already past this episode, or if there's an
        // in-progress item for a DIFFERENT episode (don't disturb active progress on another ep).
        // When the in-progress item IS this episode, proceed and replace it with the next placeholder.
        if let current {
            if current.episodeNumber > episodeNumber { persist(); return }
            if !current.streamUrl.isEmpty && current.episodeNumber != episodeNumber { persist(); return }
        }

        removeAllShowItems(aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle, in: &arr)

        // makePlaceholder returns nil only for finished shows past their final episode.
        if let placeholder = makePlaceholder(
            episodeNumber: episodeNumber + 1, from: current,
            aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle,
            imageUrl: imageUrl, totalEpisodes: totalEpisodes,
            availableEpisodes: availableEpisodes ?? current?.availableEpisodes,
            isAiring: isAiring ?? current?.isAiring,
            detailHref: detailHref
        ) {
            arr.insert(placeholder, at: 0)
            if arr.count > maxItems { arr = Array(arr.prefix(maxItems)) }
        }
        items = arr
        persist()
    }

    /// Marks a single episode as unwatched.
    /// If CW has a real in-progress item (any ep), leaves it alone.
    /// Otherwise replaces CW with "Up Next N" so the card points to this episode.
    func markUnwatched(aniListID: Int?, moduleId: String?, mediaTitle: String, episodeNumber: Int,
                       imageUrl: String? = nil, totalEpisodes: Int? = nil, availableEpisodes: Int? = nil,
                       detailHref: String? = nil, episodeHref: String? = nil) {
        guard let key = Self.watchedKey(aniListID: aniListID, moduleId: moduleId,
                                        mediaTitle: mediaTitle, episodeNumber: episodeNumber)
        else { return }
        spellOutCompleted(aniListID: aniListID)
        watchedKeys.remove(key)
        removeWatchedHref(aniListID: aniListID, moduleId: moduleId,
                          mediaTitle: mediaTitle, episodeHref: episodeHref)

        var arr = items
        let current = arr.first(where: {
            matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
        })

        // Only update CW when it points to exactly ep N+1 (the placeholder created by marking ep N).
        // Leave CW alone for real in-progress items, higher-ep placeholders, lower-ep placeholders,
        // and absent items — unmarking shouldn't create unexpected CW entries.
        guard let current, current.streamUrl.isEmpty, current.episodeNumber == episodeNumber + 1 else {
            persist(); return
        }

        removeAllShowItems(aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle, in: &arr)

        if let placeholder = makePlaceholder(
            episodeNumber: episodeNumber, from: current,
            aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle,
            imageUrl: imageUrl, totalEpisodes: totalEpisodes,
            availableEpisodes: availableEpisodes ?? current.availableEpisodes,
            detailHref: detailHref
        ) {
            arr.insert(placeholder, at: 0)
            if arr.count > maxItems { arr = Array(arr.prefix(maxItems)) }
        }
        items = arr
        persist()
    }

    /// Marks eps 1..<episodeNumber as watched and creates "Up Next N" in CW.
    /// If ep N has real in-progress data it is preserved; otherwise a placeholder is created.
    func markWatched(upThrough episodeNumber: Int,
                     aniListID: Int?, moduleId: String?, mediaTitle: String,
                     imageUrl: String? = nil, totalEpisodes: Int? = nil, availableEpisodes: Int? = nil,
                     isAiring: Bool? = nil, detailHref: String? = nil, episodeHref: String? = nil,
                     seasonEpisodes: [EpisodeLink]? = nil) {
        guard episodeNumber > 0 else { return }

        // 1. Mark episodes 1...episodeNumber as watched
        for ep in 1...episodeNumber {
            if let key = Self.watchedKey(aniListID: aniListID, moduleId: moduleId,
                                         mediaTitle: mediaTitle, episodeNumber: ep) {
                watchedKeys.insert(key)
            }
        }
        // Record the season-unique href for the tapped episode, and for the ones before it in
        // its season. On a list where numbers repeat, an episode counts as watched only by its
        // href; with the tapped one's alone, every mark made the earlier episodes look unwatched.
        insertWatchedHref(aniListID: aniListID, moduleId: moduleId,
                          mediaTitle: mediaTitle, episodeHref: episodeHref)
        for earlier in Self.episodes(in: seasonEpisodes, through: episodeNumber) {
            insertWatchedHref(aniListID: aniListID, moduleId: moduleId,
                              mediaTitle: mediaTitle, episodeHref: earlier.href)
        }
        
        var arr = items
        let ref = arr.first(where: {
            matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
        })
        // Don't move CW backward — if placeholder already points past episodeNumber, leave it.
        if let ref, ref.episodeNumber > episodeNumber { persist(); return }
        removeAllShowItems(aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle, in: &arr)

        // 2. Queue up the NEXT episode (N + 1). makePlaceholder returns nil only for
        //    finished shows past their final episode; airing shows keep a caught-up card.
        let nextEp = episodeNumber + 1
        if let placeholder = makePlaceholder(
            episodeNumber: nextEp, from: ref,
            aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle,
            imageUrl: imageUrl, totalEpisodes: totalEpisodes,
            availableEpisodes: availableEpisodes ?? ref?.availableEpisodes,
            isAiring: isAiring ?? ref?.isAiring,
            detailHref: detailHref
        ) {
            arr.insert(placeholder, at: 0)
            if arr.count > maxItems { arr = Array(arr.prefix(maxItems)) }
        }
        
        items = arr
        persist()
    }

    /// Marks eps 1..<episodeNumber as unwatched and removes all show CW items.
    /// CW card disappears — the detail button shows "Start Watching".
    func markUnwatched(upThrough episodeNumber: Int,
                       aniListID: Int?, moduleId: String?, mediaTitle: String) {
        guard episodeNumber > 1 else { return }
        spellOutCompleted(aniListID: aniListID)
        for ep in 1..<episodeNumber {
            if let key = Self.watchedKey(aniListID: aniListID, moduleId: moduleId,
                                         mediaTitle: mediaTitle, episodeNumber: ep) {
                watchedKeys.remove(key)
            }
        }
        var arr = items
        removeAllShowItems(aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle, in: &arr)
        items = arr
        persist()
    }

    /// Unified entry point for all UI mark/unmark calls.
    ///
    /// Mark watched: applies local (1...ep) + pushes to AniList/MAL. Returns `.applied`.
    /// Mark unwatched: clears local ep + any orphaned keys above ep. If remote progress would
    /// decrease, returns `.needsConfirmation` — local is already applied; caller shows a dialog.
    func markEpisode(_ ep: Int, asWatched: Bool, context: MarkContext) async -> MarkResult {
        if asWatched {
            markWatched(
                upThrough: ep,
                aniListID: context.aniListID, moduleId: context.moduleId,
                mediaTitle: context.mediaTitle, imageUrl: context.imageUrl,
                totalEpisodes: context.totalEpisodes, availableEpisodes: context.availableEpisodes,
                isAiring: context.isAiring,
                detailHref: context.detailHref, episodeHref: context.episodeHref,
                seasonEpisodes: context.seasonEpisodes
            )
            await pushRemoteProgress(ep: ep, context: context)
            return .applied
        }

        // Remap the global (module-absolute) episode onto the correct season entry, so the
        // downgrade comparison and the remote write both target the right AniList/MAL entry
        // with season-relative numbers. Single-season shows resolve to nil → behavior unchanged.
        var mapping = await SeasonChainMapper.shared.entry(
            episodeHref: context.episodeHref, anchorAniListID: context.aniListID)
        if mapping == nil {
            mapping = await SeasonChainMapper.shared.resolve(
                globalEpisode: ep, anchorAniListID: context.aniListID, anchorMALID: context.malID)
        }
        let targetAniListID = mapping?.aniListID ?? context.aniListID
        let targetMALID = mapping?.malID
            ?? context.malID
            ?? context.aniListID.flatMap { IDMappingService.shared.cachedMalId(forAnilistId: $0) }
        let relativeEp = mapping?.relativeEpisode ?? ep

        // Check downgrade BEFORE touching local state — if confirmation is needed,
        // defer the unmark into the closures so Cancel leaves the episode intact.
        let proposedProgress = relativeEp - 1
        let aniListLoggedIn = AniListAuthManager.shared.isLoggedIn
        let malLoggedIn = MALAuthManager.shared.isLoggedIn

        // Current remote progress of the TARGET entry. When we remapped to a different entry
        // than the anchor, the context's cached progress is for the wrong entry — fetch fresh.
        let aniFrom: Int?
        if aniListLoggedIn, let aid = targetAniListID {
            if mapping != nil, aid != context.aniListID {
                aniFrom = (try? await AniListProvider.shared.fetchEntry(mediaId: aid))?.progress
            } else {
                aniFrom = context.currentAniListProgress
            }
        } else {
            aniFrom = nil
        }
        let malFrom: Int?
        if malLoggedIn, mapping != nil, let mid = targetMALID {
            malFrom = (try? await MALProvider.shared.fetchEntry(mediaId: mid))?.progress
        } else {
            malFrom = malLoggedIn ? context.currentMALProgress : nil
        }

        let aniNeedsDowngrade = aniListLoggedIn && (aniFrom.map { $0 > proposedProgress } ?? false)
        let malNeedsDowngrade = malLoggedIn && (malFrom.map { $0 > proposedProgress } ?? false)

        if aniNeedsDowngrade || malNeedsDowngrade {
            let capturedContext = context
            let capturedProposed = proposedProgress
            let capturedAniListLoggedIn = aniListLoggedIn
            let capturedMalLoggedIn = malLoggedIn
            let capturedAniListID = targetAniListID
            let capturedMALID = targetMALID

            return .needsConfirmation(RemoteDowngrade(
                newProgress: capturedProposed,
                anilistFrom: aniNeedsDowngrade ? aniFrom : nil,
                malFrom: malNeedsDowngrade ? malFrom : nil,
                confirm: {
                    self.applyLocalUnmark(ep: ep, context: capturedContext)
                    let remoteStatus: MediaListStatus = capturedProposed == 0 ? .planning : .current
                    if let aid = capturedAniListID, capturedAniListLoggedIn {
                        try? await AniListLibraryService.shared.updateEntry(
                            mediaId: aid, status: remoteStatus, progress: capturedProposed)
                    }
                    if let mid = capturedMALID, capturedMalLoggedIn {
                        do {
                            try await MALLibraryService.shared.updateEntry(
                                malId: mid, status: remoteStatus, progress: capturedProposed, score: nil)
                        } catch {
                            Logger.shared.log("[Tracking] MAL unmark update failed: \(error)", type: "Error")
                        }
                    }
                },
                localOnly: {
                    self.applyLocalUnmark(ep: ep, context: capturedContext)
                }
            ))
        }

        // No remote downgrade — apply local unmark immediately.
        applyLocalUnmark(ep: ep, context: context)
        return .applied
    }

    private func applyLocalUnmark(ep: Int, context: MarkContext) {
        markUnwatched(
            aniListID: context.aniListID, moduleId: context.moduleId,
            mediaTitle: context.mediaTitle, episodeNumber: ep,
            imageUrl: context.imageUrl, totalEpisodes: context.totalEpisodes,
            availableEpisodes: context.availableEpisodes, detailHref: context.detailHref,
            episodeHref: context.episodeHref
        )
        let keysAbove = watchedKeys.filter { key in
            if let aid = context.aniListID, key.hasPrefix("a:\(aid):") {
                let suffix = key.dropFirst("a:\(aid):".count)
                return Int(suffix).map { $0 > ep } ?? false
            }
            if let mid = context.moduleId, !mid.isEmpty {
                let canonical = context.mediaTitle.trimmingCharacters(in: .whitespaces).lowercased()
                let prefix = "m:\(mid):\(canonical):"
                if key.hasPrefix(prefix) {
                    let suffix = key.dropFirst(prefix.count)
                    return Int(suffix).map { $0 > ep } ?? false
                }
            }
            return false
        }
        if !keysAbove.isEmpty {
            watchedKeys.subtract(keysAbove)
        }
        // The later episodes of its season by href too: their href markers kept them looking
        // watched after the numbers above were cleared.
        for later in (context.seasonEpisodes ?? []) where Int(later.number) >= ep {
            removeWatchedHref(aniListID: context.aniListID, moduleId: context.moduleId,
                              mediaTitle: context.mediaTitle, episodeHref: later.href)
        }
        persist()
    }

    /// `run`'s episodes numbered 1 through `number`.
    nonisolated static func episodes(in run: [EpisodeLink]?, through number: Int) -> [EpisodeLink] {
        (run ?? []).filter { let n = Int($0.number); return n >= 1 && n <= number }
    }

    /// A show's episode list cut where its numbering starts over: one run per season on a list
    /// of every season (1…12, 1…12), one run for a list with sub and dub entries side by side
    /// (1, 1, 2, 2…). A list counting down is read from its end.
    nonisolated static func episodeRuns(_ episodes: [EpisodeLink]) -> [[EpisodeLink]] {
        guard let first = episodes.first, let last = episodes.last else { return [] }
        let ordered = first.number > last.number ? Array(episodes.reversed()) : episodes
        var runs: [[EpisodeLink]] = []
        var current: [EpisodeLink] = []
        for episode in ordered {
            if let previous = current.last, episode.number < previous.number {
                runs.append(current)
                current = []
            }
            current.append(episode)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    // MARK: - Private Helpers

    private func matchesShow(_ item: ContinueWatchingItem,
                             aniListID: Int?, moduleId: String?, mediaTitle: String) -> Bool {
        if let aid = aniListID { return item.aniListID == aid }
        if let mid = moduleId { return item.moduleId == mid && item.mediaTitle == mediaTitle }
        return false
    }

    /// Removes every item for the given show from `arr`.
    private func removeAllShowItems(aniListID: Int?, moduleId: String?, mediaTitle: String,
                                    in arr: inout [ContinueWatchingItem]) {
        arr.removeAll { matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle) }
    }

    /// Convenience overload — derives show identifiers from an existing item.
    private func removeAllShowItems(for item: ContinueWatchingItem,
                                    in arr: inout [ContinueWatchingItem]) {
        removeAllShowItems(aniListID: item.aniListID, moduleId: item.moduleId,
                           mediaTitle: item.mediaTitle, in: &arr)
        // A file played where it lies (a Mac's) has no show behind it, so it's its own address:
        // without this, every play of it left another card.
        if item.localImportName == nil, Self.isLocalFile(item) {
            arr.removeAll { $0.streamUrl == item.streamUrl }
        }
    }

    /// A video file of its own rather than an episode: an imported copy, or a file opened in
    /// place. A downloaded episode is a file too, but it belongs to a show, which has its next.
    static func isLocalFile(_ item: ContinueWatchingItem) -> Bool {
        if item.localImportName != nil { return true }
        return item.aniListID == nil && item.moduleId == nil && (URL(string: item.streamUrl)?.isFileURL ?? false)
    }

    /// Builds a placeholder (streamUrl: "") for `episodeNumber`.
    /// Fields from `source` take priority over the individual fallback params.
    /// Returns nil when imageUrl is unavailable or episodeNumber exceeds availableEpisodes (or totalEpisodes).
    /// Pass `id` to keep a refreshed placeholder's identity stable — regenerating the UUID for a
    /// logically-unchanged card changes its ForEach row identity, which tears down any in-flight
    /// NavigationLink push (e.g. tapping an "Up Next" card pops back to Home).
    private func makePlaceholder(episodeNumber: Int,
                                 from source: ContinueWatchingItem?,
                                 aniListID: Int?, moduleId: String?, mediaTitle: String,
                                 imageUrl: String?, totalEpisodes: Int?,
                                 availableEpisodes: Int? = nil,
                                 isAiring: Bool? = nil,
                                 detailHref: String?,
                                 lastWatchedAt: Date = .now,
                                 aniListUpdatedAt: Int? = nil,
                                 id: UUID = UUID()) -> ContinueWatchingItem? {
        let srcImageUrl   = [source?.imageUrl, imageUrl].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? ""
        let srcAniListID  = source?.aniListID ?? aniListID
        let srcModuleId   = source?.moduleId ?? moduleId
        let srcMediaTitle = source?.mediaTitle ?? mediaTitle
        let srcDetailHref = source?.detailHref ?? detailHref

        // Use the largest known totalEpisodes — stale module counts are often 1 and would
        // incorrectly cap a multi-episode show if we took the minimum or first-non-nil.
        let srcTotalEps = [totalEpisodes, source?.totalEpisodes].compactMap { $0 }.max()

        // availableEpisodes — how many are currently aired; may be < total for ongoing shows
        let srcAvailable = availableEpisodes ?? source?.availableEpisodes
        let srcIsAiring = isAiring ?? source?.isAiring

        // Allow empty imageUrl — card display falls back to TVDB thumbnail or gray placeholder

        // Single source of truth for "is there a slot for this episode?".
        // - Airing shows: always keep the placeholder. When episodeNumber is one past the
        //   currently-aired count it renders as the "Caught up" card and flips to "Up Next"
        //   once a new episode airs.
        // - Finished shows: totalEpisodes is the definitive cap (fall back to available count).
        // - Unknown airing status (e.g. module-only): cap by the aired/available count, then total.
        if srcIsAiring == true {
            // keep — caught-up card
        } else if srcIsAiring == false {
            let cap = srcTotalEps ?? srcAvailable
            if let cap, cap > 0, episodeNumber > cap {
                Logger.shared.log("[CW] No more episodes (ep \(episodeNumber) > cap \(cap)), no placeholder created.", type: "General")
                return nil
            }
        } else {
            let cap = srcAvailable ?? srcTotalEps
            if let cap, cap > 0, episodeNumber > cap {
                Logger.shared.log("[CW] No more episodes (ep \(episodeNumber) > cap \(cap), unknown airing), no placeholder created.", type: "General")
                return nil
            }
        }

        return ContinueWatchingItem(
            id: id, mediaTitle: srcMediaTitle, episodeNumber: episodeNumber,
            episodeTitle: nil, imageUrl: srcImageUrl, streamUrl: "",
            headers: nil, subtitle: nil, streamTitle: nil, aniListID: srcAniListID,
            malID: source?.malID,
            moduleId: srcModuleId, detailHref: srcDetailHref,
            watchedSeconds: 0, totalSeconds: 0, totalEpisodes: srcTotalEps,
            availableEpisodes: srcAvailable,
            isAiring: srcIsAiring,
            lastWatchedAt: lastWatchedAt,
            thumbnailUrl: nil,
            aniListUpdatedAt: aniListUpdatedAt ?? source?.aniListUpdatedAt
        )
    }

    // MARK: - New Episode Notification

    /// Call this from a detail view after loading episode data to handle ongoing shows.
    /// - If CW has a placeholder for this show whose target ep IS within `availableEpisodes`,
    ///   it refreshes the stored `availableEpisodes` count so the card displays correctly.
    /// - If no CW entry exists but the user has watched episodes and a new one is available
    ///   beyond their last-watched ep, it re-creates the "Up Next" placeholder.
    /// - If the user is on the last available episode, ensures no stale placeholder lingers.
    func notifyNewEpisodesAvailable(aniListID: Int?, moduleId: String?, mediaTitle: String,
                                    availableEpisodes: Int, imageUrl: String? = nil,
                                    totalEpisodes: Int? = nil, isAiring: Bool? = nil, detailHref: String? = nil) {
        guard availableEpisodes > 0 else { return }

        var arr = items
        let existing = arr.first(where: {
            matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
        })

        if let existing {
            // Case 1 & 2: Self-heal existing placeholders and real items so they always reflect the latest accurate availability
            arr.removeAll { matchesShow($0, aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle) }
            
            if existing.streamUrl.isEmpty {
                // If the updated cap reveals that the user is actually caught up, makePlaceholder will return nil
                // and the stale "Up Next" placeholder will be automatically deleted.
                Logger.shared.log("[CW] notifyNew: re-evaluating placeholder ep=\(existing.episodeNumber) avail=\(availableEpisodes) totalEps=\(String(describing: totalEpisodes ?? existing.totalEpisodes)) isAiring=\(String(describing: isAiring ?? existing.isAiring)) title=\(mediaTitle)", type: "Debug")
                if let updated = makePlaceholder(
                    episodeNumber: existing.episodeNumber, from: existing,
                    aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle,
                    imageUrl: imageUrl, totalEpisodes: totalEpisodes ?? existing.totalEpisodes,
                    availableEpisodes: availableEpisodes, isAiring: isAiring ?? existing.isAiring, detailHref: detailHref ?? existing.detailHref,
                    lastWatchedAt: existing.lastWatchedAt, id: existing.id
                ) {
                    arr.insert(updated, at: 0)
                } else {
                    Logger.shared.log("[CW] notifyNew: placeholder ep=\(existing.episodeNumber) was DELETED (makePlaceholder returned nil)", type: "Debug")
                }
            } else {
                // Real in-progress item: forcefully override with the latest accurate counts
                var updated = existing
                updated.availableEpisodes = availableEpisodes
                updated.isAiring = isAiring ?? updated.isAiring
                if let newTotal = totalEpisodes { updated.totalEpisodes = newTotal }
                arr.insert(updated, at: 0)
            }
            items = arr
            persist()
            return
        }

        // Case 3: no CW entry — check if user has watched episodes and there's a new one waiting
        // Find the highest episode the user has watched for this show
        let highestWatched: Int = {
            if let aid = aniListID {
                let prefix = "a:\(aid):"
                return watchedKeys
                    .filter { $0.hasPrefix(prefix) }
                    .compactMap { Int($0.dropFirst(prefix.count)) }
                    .max() ?? 0
            } else if let mid = moduleId, !mid.isEmpty {
                let prefix = "m:\(mid):\(mediaTitle):"
                return watchedKeys
                    .filter { $0.hasPrefix(prefix) }
                    .compactMap { Int($0.dropFirst(prefix.count)) }
                    .max() ?? 0
            }
            return 0
        }()

        guard highestWatched > 0 else { return }  // user hasn't watched anything yet
        let nextEp = highestWatched + 1
        guard nextEp <= availableEpisodes else { return }  // still caught up

        // New episode is available beyond what the user has watched — recreate "Up Next" card
        Logger.shared.log("[CW] New episode available: Up Next ep \(nextEp) (available: \(availableEpisodes))", type: "General")
        if let placeholder = makePlaceholder(
            episodeNumber: nextEp, from: nil,
            aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle,
            imageUrl: imageUrl, totalEpisodes: totalEpisodes,
            availableEpisodes: availableEpisodes, isAiring: isAiring, detailHref: detailHref
        ) {
            arr.insert(placeholder, at: 0)
            if arr.count > maxItems { arr = Array(arr.prefix(maxItems)) }
            items = arr
            persist()
        }
    }

    /// Private overload used by save() — marks an item's episode as watched in watchedKeys,
    /// and records the season-unique href marker so a flat multi-season list doesn't show the
    /// same-numbered episode of another season as completed.
    private func markWatched(_ item: ContinueWatchingItem) {
        if let key = Self.watchedKey(aniListID: item.aniListID, moduleId: item.moduleId,
                                     mediaTitle: item.mediaTitle, episodeNumber: item.episodeNumber) {
            watchedKeys.insert(key)
        }
        insertWatchedHref(aniListID: item.aniListID, moduleId: item.moduleId,
                          mediaTitle: item.mediaTitle, episodeHref: item.episodeHref)
    }

    private static func watchedKey(aniListID: Int?, moduleId: String?,
                                   mediaTitle: String, episodeNumber: Int) -> String? {
        if let aid = aniListID { return "a:\(aid):\(episodeNumber)" }
        if let mid = moduleId, !mid.isEmpty {
            let canonical = mediaTitle.trimmingCharacters(in: .whitespaces).lowercased()
            return "m:\(mid):\(canonical):\(episodeNumber)"
        }
        return nil
    }

    /// Season-unique watched marker for one episode, namespaced by show identity so a whole
    /// show's markers can be found/cleared by prefix. Nil when the href is empty or the show
    /// has no identity (mirrors `watchedKey`'s aniListID-then-module precedence).
    private static func watchedHrefKey(aniListID: Int?, moduleId: String?,
                                       mediaTitle: String, episodeHref: String?) -> String? {
        guard let href = episodeHref, !href.isEmpty else { return nil }
        if let aid = aniListID { return "ah:\(aid):\(href)" }
        if let mid = moduleId, !mid.isEmpty {
            let canonical = mediaTitle.trimmingCharacters(in: .whitespaces).lowercased()
            return "mh:\(mid):\(canonical):\(href)"
        }
        return nil
    }

    /// The prefix shared by every href marker of a show — used to test/clear them in bulk.
    private static func watchedHrefPrefix(aniListID: Int?, moduleId: String?, mediaTitle: String) -> String? {
        if let aid = aniListID { return "ah:\(aid):" }
        if let mid = moduleId, !mid.isEmpty {
            let canonical = mediaTitle.trimmingCharacters(in: .whitespaces).lowercased()
            return "mh:\(mid):\(canonical):"
        }
        return nil
    }

    /// True if this exact episode (by unique href) was completed/marked in-app.
    func isWatchedHref(aniListID: Int?, moduleId: String?, mediaTitle: String, episodeHref: String?) -> Bool {
        guard let key = Self.watchedHrefKey(aniListID: aniListID, moduleId: moduleId,
                                            mediaTitle: mediaTitle, episodeHref: episodeHref) else { return false }
        return watchedHrefKeys.contains(key)
    }

    /// True if the show has any href marker — i.e. the user has completed/marked an episode of
    /// it in-app. Gates the season-aware watched rule so untouched shows keep legacy behavior.
    func hasAnyWatchedHref(aniListID: Int?, moduleId: String?, mediaTitle: String) -> Bool {
        guard let prefix = Self.watchedHrefPrefix(aniListID: aniListID, moduleId: moduleId, mediaTitle: mediaTitle)
        else { return false }
        return watchedHrefKeys.contains { $0.hasPrefix(prefix) }
    }

    private func insertWatchedHref(aniListID: Int?, moduleId: String?, mediaTitle: String, episodeHref: String?) {
        guard let key = Self.watchedHrefKey(aniListID: aniListID, moduleId: moduleId,
                                            mediaTitle: mediaTitle, episodeHref: episodeHref) else { return }
        watchedHrefKeys.insert(key)
    }

    private func removeWatchedHref(aniListID: Int?, moduleId: String?, mediaTitle: String, episodeHref: String?) {
        guard let key = Self.watchedHrefKey(aniListID: aniListID, moduleId: moduleId,
                                            mediaTitle: mediaTitle, episodeHref: episodeHref) else { return }
        watchedHrefKeys.remove(key)
    }

    // MARK: - Remote Tracking

    private static func trackingPref(_ key: String, default def: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? def : UserDefaults.standard.bool(forKey: key)
    }

    /// The write a remote (AniList/MAL) auto-track event should perform, or `.skip` to leave the
    /// entry untouched. `incrementRepeat` means: set the rewatch/repeat count to existing + 1.
    /// A read of the current remote entry, as tracking needs it. `.found(nil)` means the show
    /// isn't on the list, so tracking adds it; `.unreadable` means the list couldn't be read, so
    /// tracking must leave it alone. They used to be one case, and a rate limit or a dropped
    /// connection wrote a fresh Watching entry over a Rewatching or Completed one.
    enum TrackingRead {
        case found(LibraryEntry?)
        case unreadable(Error)
    }

    static func readForTracking(logAs service: String? = nil,
                                _ fetch: () async throws -> LibraryEntry?) async -> TrackingRead {
        do {
            return .found(try await fetch())
        } catch {
            if let service {
                Logger.shared.log(
                    "[Tracking] \(service) skip: couldn't read the current entry (\(error)) — left as it is rather than reset to Watching",
                    type: "Error")
            }
            return .unreadable(error)
        }
    }

    enum RemoteTrackDecision: Equatable {
        case skip
        case write(status: MediaListStatus, progress: Int, incrementRepeat: Bool)
    }

    /// Decides the remote auto-track write for a watched-episode event, shared by AniList and MAL
    /// so both obey the same rewatch convention:
    ///  • A COMPLETED entry begins a rewatch, and the rewatch is counted as it starts — REPEATING
    ///    at the watched episode for multi-episode shows, or a straight repeat-count bump for
    ///    single-episode entries. "Never reduce progress" does not stop this: a rewatch is not a
    ///    reduction, and skipping it left finished shows looking untouched after a rewatch. The
    ///    finale alone is no rewatch: it would sit at "rewatching 12/12" with nothing to complete it.
    ///  • A REPEATING (rewatching) entry stays REPEATING until the finale, then completes — with no
    ///    second bump, since the rewatch was counted when it began. (Previously it was demoted to
    ///    CURRENT — the "rewatching → watching" bug.)
    ///  • Any other status advances to CURRENT, or COMPLETED at the finale.
    /// `skipRewatch` is the "never reduce progress" setting: it only refuses to write an episode at
    /// or below the one already tracked. `currentStatus == nil` means there is no existing remote
    /// entry. Returns `.skip` when the event must not touch the entry. Pure, no side effects.
    nonisolated static func remoteTrackDecision(
        currentStatus: MediaListStatus?, currentProgress: Int,
        watchedEpisode ep: Int, totalEpisodes: Int?, isCompleted: Bool,
        skipRewatch: Bool) -> RemoteTrackDecision {
        switch currentStatus {
        case .completed:
            if totalEpisodes == 1 { return .write(status: .completed, progress: ep, incrementRepeat: true) }
            if isCompleted { return .skip }
            return .write(status: .repeating, progress: ep, incrementRepeat: true)
        case .repeating:
            if isCompleted { return .write(status: .completed, progress: ep, incrementRepeat: false) }
            if skipRewatch && ep <= currentProgress { return .skip }
            return .write(status: .repeating, progress: ep, incrementRepeat: false)
        default:
            if skipRewatch && ep <= currentProgress { return .skip }
            return .write(status: isCompleted ? .completed : .current, progress: ep, incrementRepeat: false)
        }
    }

    /// `remoteTrackDecision`, less one case: a title Simkl has as completed is never touched.
    /// Simkl stores completion without episode history — its developer: "Completed = always mean
    /// all episodes were watched" — and a rewatch is a Pro-only session this app does not create.
    nonisolated static func simklTrackDecision(
        currentStatus: MediaListStatus?, currentProgress: Int,
        watchedEpisode ep: Int, totalEpisodes: Int?, isCompleted: Bool,
        skipRewatch: Bool) -> SimklTrackWrite? {
        if currentStatus == .completed { return nil }
        switch remoteTrackDecision(currentStatus: currentStatus, currentProgress: currentProgress,
                                   watchedEpisode: ep, totalEpisodes: totalEpisodes,
                                   isCompleted: isCompleted, skipRewatch: skipRewatch) {
        case .skip:
            return nil
        case let .write(status, progress, _):
            return SimklTrackWrite(status: status == .repeating ? .current : status, progress: progress)
        }
    }

    /// Pushes episode progress to AniList and MAL, replicating the player's full tracking logic.
    /// Handles .completed (rewatch), .repeating, and .current status correctly for both services.
    func pushRemoteProgress(ep rawEp: Int, context: MarkContext, automatic: Bool = false) async {
        if automatic, !(await automaticTrackingAllowed(aniListID: context.aniListID, malID: context.malID)) {
            LocalLibraryManager.shared.recordWatched(context: context, episode: rawEp)
            return
        }
        let aniListEnabled = Self.trackingPref("aniListTrackingEnabled", default: true)
        let malEnabled     = Self.trackingPref("malTrackingEnabled", default: true)
        let simklEnabled   = Self.trackingPref("simklTrackingEnabled", default: true)
        let skipRewatch    = Self.trackingPref("skipReWatchTracking", default: true)

        // Remap a module's global (absolute) episode number to the correct season entry
        // and season-relative number. Falls back to the raw values when unresolved.
        var ep = rawEp
        var aniListID = context.aniListID
        var malID = context.malID
        var totalEpisodes = context.totalEpisodes
        var season = await SeasonChainMapper.shared.entry(
            episodeHref: context.episodeHref, anchorAniListID: context.aniListID)
        if season == nil {
            season = await SeasonChainMapper.shared.resolve(
                globalEpisode: rawEp, anchorAniListID: context.aniListID, anchorMALID: context.malID)
        }
        if let mapping = season {
            ep = mapping.relativeEpisode
            aniListID = mapping.aniListID ?? aniListID
            malID = mapping.malID ?? malID
            totalEpisodes = mapping.seasonEpisodeCount ?? totalEpisodes
        } else if let anchorAniList = context.aniListID,
                  let off = TVDBMappingService.shared.cachedEpOffset(for: anchorAniList, provider: .anilist),
                  off > 0, rawEp - off > 0 {
            // Fallback tier 1: anchor is itself a later cour within one tvdb_season.
            ep = rawEp - off
        } else if let anchorAniList = context.aniListID, let total = context.totalEpisodes, total > 0,
                  rawEp > total,
                  let carried = await SequelOverflow.resolve(aniListID: anchorAniList, episode: rawEp) {
            // Fallback tier 2: past the season's end with no TVDB mapping (a new season isn't in
            // it yet) — the next season along AniList's sequels, not "13 / 12" on this one.
            ep = carried.episode
            aniListID = carried.aniListID
            malID = carried.malID
            totalEpisodes = carried.seasonEpisodeCount
            Logger.shared.log("[Tracking] sequel carry: ep \(rawEp) of \(anchorAniList) -> ep \(ep) of \(carried.aniListID)", type: "Debug")
        }

        // The user's tracking links win over the automatic ids. Applied after season mapping so
        // a link set for one season's entry never absorbs another season's episodes.
        let moduleKey = TrackingLinkResolver.moduleLinksApply(
            anchorAniListID: context.aniListID, anchorMALID: context.malID,
            mappedAniListID: aniListID, mappedMALID: malID)
            ? TrackingLinkStore.moduleKey(moduleId: context.moduleId, detailHref: context.detailHref)
            : nil
        let linked = await TrackingLinkResolver.resolve(aniListID: aniListID, malID: malID, moduleKey: moduleKey)
        aniListID = linked.anilist
        malID = linked.mal
        let simklID = linked.simkl

        if automatic, !(await automaticTrackingAllowed(aniListID: aniListID, malID: malID)) {
            LocalLibraryManager.shared.recordWatched(context: context, episode: rawEp)
            return
        }

        // An airing show is never "completed": even if a stale module reports
        // totalEpisodes as the currently-aired count, more episodes are still coming.
        let isCompleted = context.isAiring != true && totalEpisodes != nil && totalEpisodes == ep

        // The status the tracker held before this write, for the on-device library below.
        var remoteStatusBefore: MediaListStatus?

        // --- AniList ---
        if aniListEnabled, AniListAuthManager.shared.isLoggedIn {
            let resolvedAniListID: Int?
            if let aid = aniListID {
                resolvedAniListID = aid
            } else if let mid = malID {
                resolvedAniListID = await IDMappingService.shared.anilistId(forMALId: mid)
            } else {
                resolvedAniListID = nil
            }
            if let aid = resolvedAniListID,
               case .found(let current) = await Self.readForTracking(logAs: "AniList", {
                   try await AniListProvider.shared.fetchEntry(mediaId: aid)
               }) {
                remoteStatusBefore = current?.status
                let decision = Self.remoteTrackDecision(
                    currentStatus: current?.status, currentProgress: current?.progress ?? 0,
                    watchedEpisode: ep, totalEpisodes: totalEpisodes,
                    isCompleted: isCompleted, skipRewatch: skipRewatch)
                switch decision {
                case .skip:
                    Logger.shared.log("[Tracking] AniList skip: ep \(ep) (status \(current?.status.rawValue ?? "none"), tracked \(current?.progress ?? 0))", type: "Info")
                case let .write(status, progress, incrementRepeat):
                    if incrementRepeat {
                        let newRepeat = (current?.timesRewatched ?? 0) + 1
                        Logger.shared.log("[Tracking] AniList rewatch counted: \(status.rawValue) ep \(progress), repeat → \(newRepeat)", type: "Info")
                        try? await AniListLibraryService.shared.updateEntry(
                            mediaId: aid, status: status, progress: progress, repeat: newRepeat)
                    } else {
                        Logger.shared.log("[Tracking] AniList update: \(status.rawValue) ep \(progress)", type: "Info")
                        try? await AniListLibraryService.shared.updateEntry(
                            mediaId: aid, status: status, progress: progress)
                    }
                }
            }
        }

        // --- MAL ---
        if malEnabled, MALAuthManager.shared.isLoggedIn {
            let resolvedMALID: Int?
            if let mid = malID {
                resolvedMALID = mid
            } else if let aid = aniListID {
                resolvedMALID = await IDMappingService.shared.malId(forAnilistId: aid)
            } else {
                resolvedMALID = nil
            }
            if let mid = resolvedMALID,
               case .found(let current) = await Self.readForTracking(logAs: "MAL", {
                   try await MALProvider.shared.fetchEntry(mediaId: mid)
               }) {
                if remoteStatusBefore == nil { remoteStatusBefore = current?.status }
                let decision = Self.remoteTrackDecision(
                    currentStatus: current?.status, currentProgress: current?.progress ?? 0,
                    watchedEpisode: ep, totalEpisodes: totalEpisodes,
                    isCompleted: isCompleted, skipRewatch: skipRewatch)
                switch decision {
                case .skip:
                    Logger.shared.log("[Tracking] MAL skip: ep \(ep) (status \(current?.status.rawValue ?? "none"), tracked \(current?.progress ?? 0))", type: "Info")
                case let .write(status, progress, incrementRepeat):
                    do {
                        if incrementRepeat {
                            let newRepeat = (current?.timesRewatched ?? 0) + 1
                            try await MALLibraryService.shared.updateEntry(
                                malId: mid, status: status, progress: progress, score: nil,
                                numTimesRewatched: newRepeat)
                            Logger.shared.log("[Tracking] MAL rewatch counted: \(status.rawValue) ep \(progress), num_times_rewatched → \(newRepeat)", type: "Info")
                        } else {
                            try await MALLibraryService.shared.updateEntry(
                                malId: mid, status: status, progress: progress, score: nil)
                            Logger.shared.log("[Tracking] MAL update: \(status.rawValue) ep \(progress), malId \(mid)", type: "Info")
                        }
                    } catch {
                        Logger.shared.log("[Tracking] MAL update failed: \(error)", type: "Error")
                    }
                }
            }
        }

        // --- Simkl ---
        // Episodes only — manga is tracked through MangaTrackingCoordinator and never reaches here.
        if simklEnabled, SimklAuthManager.shared.isLoggedIn {
            // Simkl's cache is keyed by MyAnimeList id where there is one; resolve it the same way
            // the MyAnimeList block does.
            var simklMAL = malID
            if simklMAL == nil, let aid = aniListID {
                simklMAL = await IDMappingService.shared.malId(forAnilistId: aid)
            }
            if simklMAL != nil || aniListID != nil || simklID != nil {
                let current = SimklLibraryService.shared.cachedEntry(malId: simklMAL, anilistId: aniListID, simklId: simklID)
                if let write = Self.simklTrackDecision(
                    currentStatus: current?.status, currentProgress: current?.progress ?? 0,
                    watchedEpisode: ep, totalEpisodes: totalEpisodes,
                    isCompleted: isCompleted, skipRewatch: skipRewatch) {
                    Logger.shared.log("[Tracking] Simkl update: \(write.status.rawValue) ep \(write.progress)", type: "Info")
                    await SimklLibraryService.shared.writeNow(
                        malId: simklMAL, anilistId: aniListID, simklId: simklID, status: write.status,
                        progress: write.progress, score: 0, format: .point10,
                        title: context.mediaTitle)
                } else {
                    Logger.shared.log("[Tracking] Simkl skip: ep \(ep) (status \(current?.status.rawValue ?? "none"), tracked \(current?.progress ?? 0))", type: "Info")
                }
            }
        }

        // Mirror into the on-device library using the anchor context + the absolute watched
        // episode, so completion and the final episode are captured even when Continue Watching
        // drops the finished card. Gated by localAutoTrackEnabled inside recordWatched, so it runs
        // regardless of provider login/tracking toggles. A rewatch there is one here too — the
        // decision above writes REPEATING for a completed or repeating entry.
        let rewatching = remoteStatusBefore == .repeating
            || (remoteStatusBefore == .completed && !isCompleted && totalEpisodes != 1)
        LocalLibraryManager.shared.recordWatched(context: context, episode: rawEp,
                                                 remoteStatus: rewatching ? .repeating : nil)

        let aniListWillWrite = aniListEnabled && AniListAuthManager.shared.isLoggedIn
        let malWillWrite     = malEnabled && MALAuthManager.shared.isLoggedIn
        if aniListWillWrite || malWillWrite {
            NotificationCenter.default.post(name: .remoteLibraryProgressDidPush, object: nil)
        }
    }

    private func automaticTrackingAllowed(aniListID: Int?, malID: Int?) async -> Bool {
        var aniListID = aniListID
        var malID = malID
        if aniListID == nil, let mid = malID {
            aniListID = await IDMappingService.shared.anilistId(forMALId: mid)
        } else if malID == nil, let aid = aniListID {
            malID = await IDMappingService.shared.malId(forAnilistId: aid)
        }
        let preferences = AniListMappingManager.shared
        if let aid = aniListID, !preferences.automaticTrackingEnabled(provider: .anilist, mediaId: aid) {
            return false
        }
        if let mid = malID, !preferences.automaticTrackingEnabled(provider: .mal, mediaId: mid) {
            return false
        }
        return true
    }

    // MARK: - Migrations

    private func runLegacyDataMigration() async {
        // Re-key module entries stored with non-canonical (mixed-case/padded) mediaTitle.
        let nonCanonicalModuleKeys = watchedKeys.filter { key in
            guard key.hasPrefix("m:") else { return false }
            let parts = key.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4 else { return false }
            let storedTitle = String(parts[2])
            let canonical = storedTitle.trimmingCharacters(in: .whitespaces).lowercased()
            return storedTitle != canonical
        }
        if !nonCanonicalModuleKeys.isEmpty {
            var updated = watchedKeys
            for key in nonCanonicalModuleKeys {
                let parts = key.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
                guard parts.count == 4 else { continue }
                let mid = String(parts[1])
                let title = String(parts[2])
                let ep = String(parts[3])
                let canonical = title.trimmingCharacters(in: .whitespaces).lowercased()
                updated.remove(key)
                updated.insert("m:\(mid):\(canonical):\(ep)")
            }
            await MainActor.run {
                watchedKeys = updated
                persist()
            }
        }

        let legacyItems = items.filter { $0.isAiring == nil }
        guard !legacyItems.isEmpty else { return }

        for item in legacyItems {
            guard let mediaId = item.aniListID, let media = try? await AniListService.shared.detail(id: mediaId) else { continue }
            
            let avail = media.nextAiringEpisode.map { $0.episode - 1 } ?? 0
            if avail > 0 {
                await MainActor.run {
                    self.notifyNewEpisodesAvailable(
                        aniListID: mediaId, moduleId: item.moduleId, mediaTitle: item.mediaTitle,
                        availableEpisodes: avail, imageUrl: item.imageUrl, totalEpisodes: media.episodes,
                        isAiring: media.status == "RELEASING", detailHref: item.detailHref
                    )
                }
            } else {
                await MainActor.run {
                    var arr = self.items
                    if let idx = arr.firstIndex(where: { $0.id == item.id }) {
                        arr[idx].isAiring = false
                        arr[idx].totalEpisodes = media.episodes ?? arr[idx].totalEpisodes
                        self.items = arr
                        self.persist()
                    }
                }
            }
        }
    }

    // MARK: - Sort

    // MARK: - Persistence

    private func persist() {
        items = items.sorted(by: ContinueWatchingItem.comesBefore)
        do {
            let stored = items.enumerated().map { index, item in
                guard index >= Self.fullItems else { return item }
                var slim = item
                slim.allStreams = nil
                slim.allSubtitles = nil
                return slim
            }
            let data = try JSONEncoder().encode(stored)
            UserDefaults.standard.set(data, forKey: Keys.storage)
            let watchedData = try JSONEncoder().encode(watchedKeys)
            UserDefaults.standard.set(watchedData, forKey: Keys.watched)
            let watchedHrefData = try JSONEncoder().encode(watchedHrefKeys)
            UserDefaults.standard.set(watchedHrefData, forKey: Keys.watchedHrefs)
            UserDefaults.standard.set(try JSONEncoder().encode(completedShows), forKey: Keys.completedShows)
        } catch {
            assertionFailure("ContinueWatchingManager: encode failed — \(error)")
        }
    }

    // MARK: - Backup Restore

    /// Replaces all Continue Watching state from a backup: writes storage *and* refreshes
    /// the published properties, because this singleton only ever reads storage once, from
    /// `init`. Stamps the current data version so a later `load()` doesn't treat the
    /// restored data as a stale schema and wipe it.
    func restore(items newItems: [ContinueWatchingItem],
                 watchedKeys newWatchedKeys: Set<String>,
                 watchedHrefKeys newWatchedHrefKeys: Set<String>) {
        items = newItems
        watchedKeys = newWatchedKeys
        watchedHrefKeys = newWatchedHrefKeys
        UserDefaults.standard.set(Self.currentDataVersion, forKey: Keys.dataVersion)
        persist()
    }

    /// Local-file cards saved before the import prefix was hidden were titled with it
    /// ("B0071143-E426-…-Episode 3"). Re-titled through the JSON, as the title is a `let`.
    private static func strippingImportPrefixes(_ items: [ContinueWatchingItem]) -> [ContinueWatchingItem] {
        items.map { item in
            guard item.localImportName != nil else { return item }
            let clean = LocalPlaybackCoordinator.strippingImportPrefix(item.mediaTitle)
            guard clean != item.mediaTitle,
                  let data = try? JSONEncoder().encode(item),
                  var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return item }
            object["mediaTitle"] = clean
            guard let fixed = try? JSONSerialization.data(withJSONObject: object),
                  let decoded = try? JSONDecoder().decode(ContinueWatchingItem.self, from: fixed) else { return item }
            return decoded
        }
    }

    /// After a profile switch: what the new profile saved, and nothing of the last one's.
    func reloadForProfileSwitch() {
        items = []
        watchedKeys = []
        watchedHrefKeys = []
        resetFloors = [:]
        completedShows = [:]
        load()
    }

    private func load() {
        let storedVersion = UserDefaults.standard.integer(forKey: Keys.dataVersion)
        if storedVersion != Self.currentDataVersion {
            UserDefaults.standard.removeObject(forKey: Keys.storage)
            UserDefaults.standard.removeObject(forKey: Keys.watched)
            // Must be cleared with the rest: leaving the href markers behind after a version
            // wipe left episodes flagged watched with no items backing them, and `isWatchedHref`
            // takes priority over the (now empty) number keys — so a migration silently marked
            // episodes of a freshly-cleared show as already seen.
            UserDefaults.standard.removeObject(forKey: Keys.watchedHrefs)
            UserDefaults.standard.set(Self.currentDataVersion, forKey: Keys.dataVersion)
            return
        }
        if let data = UserDefaults.standard.data(forKey: Keys.storage),
           let decoded = try? JSONDecoder().decode([ContinueWatchingItem].self, from: data) {
            items = Self.strippingImportPrefixes(decoded).sorted(by: ContinueWatchingItem.comesBefore)
        }
        if let wdata = UserDefaults.standard.data(forKey: Keys.watched),
           let wdecoded = try? JSONDecoder().decode(Set<String>.self, from: wdata) {
            watchedKeys = wdecoded
        }
        // Additive field introduced without a data-version bump — absent for existing installs,
        // which simply start with no href markers and keep the legacy number-key behavior.
        if let hdata = UserDefaults.standard.data(forKey: Keys.watchedHrefs),
           let hdecoded = try? JSONDecoder().decode(Set<String>.self, from: hdata) {
            watchedHrefKeys = hdecoded
        }
        if let cdata = UserDefaults.standard.data(forKey: Keys.completedShows),
           let cdecoded = try? JSONDecoder().decode([Int: Int].self, from: cdata) {
            completedShows = cdecoded
        }
        if let fdata = UserDefaults.standard.data(forKey: Keys.resetFloors),
           let fdecoded = try? JSONDecoder().decode([String: TrackerResetFloor].self, from: fdata) {
            resetFloors = Dictionary(uniqueKeysWithValues: fdecoded.compactMap { key, floor in
                Int(key).map { ($0, floor) }
            })
        }
    }
}
