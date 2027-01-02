import Foundation
import SwiftUI

// MARK: - Progress

struct ProgressBackupPayload: Codable {
    /// `ContinueWatchingManager`'s schema version. A backup from a different one is
    /// refused: the stored item shape differs, and `load()` wipes mismatched data.
    var dataVersion: Int
    var continueWatching: [ContinueWatchingItem]
    var watchedKeys: Set<String>
    var watchedHrefKeys: Set<String>
    var continueReading: [MangaReadingItem]
    var readChapters: [String: Set<String>]
    var watchHistory: [WatchProgress]
}

/// Continue Watching, Continue Reading, and watch history — the data users would be most
/// upset to lose.
struct ProgressBackupSection: BackupSection {
    typealias Payload = ProgressBackupPayload
    static var id: String { BackupSectionID.progress }

    @MainActor func export() throws -> ProgressBackupPayload? {
        let cw = ContinueWatchingManager.shared
        let manga = MangaProgressManager.shared
        return ProgressBackupPayload(
            dataVersion: ContinueWatchingManager.currentDataVersion,
            continueWatching: cw.items,
            watchedKeys: cw.watchedKeys,
            watchedHrefKeys: cw.watchedHrefKeys,
            continueReading: manga.items,
            readChapters: manga.readChapters,
            watchHistory: WatchHistoryService.shared.history)
    }

    @MainActor func apply(_ payload: ProgressBackupPayload) async throws -> [String] {
        guard payload.dataVersion == ContinueWatchingManager.currentDataVersion else {
            throw BackupSectionError.incompatibleDataVersion(
                found: payload.dataVersion,
                expected: ContinueWatchingManager.currentDataVersion)
        }
        ContinueWatchingManager.shared.restore(items: payload.continueWatching,
                                               watchedKeys: payload.watchedKeys,
                                               watchedHrefKeys: payload.watchedHrefKeys)
        MangaProgressManager.shared.restore(items: payload.continueReading,
                                            readChapters: payload.readChapters)
        WatchHistoryService.shared.restore(history: payload.watchHistory)
        return []
    }
}

// MARK: - Local Library

struct LocalLibraryBackupPayload: Codable {
    var entries: [LibraryEntry]
    var collections: [LocalCollection]
    var customListNames: [String]
    var individualSortPreferences: [String: Bool]
    /// Optional so a key the user never set stays unset on restore rather than being
    /// pinned to a default.
    var localScoreFormat: String?
    var localAutoTrackEnabled: Bool?
}

/// The user's own account-free library. For anyone not tracking through AniList or MAL
/// this is the only copy that exists.
struct LocalLibraryBackupSection: BackupSection {
    typealias Payload = LocalLibraryBackupPayload
    static var id: String { BackupSectionID.localLibrary }

    private enum Keys {
        static let customListNames = "libraryCustomListNames"
        static let sortPreferences = "individualSortPreferences"
        static let scoreFormat = "localScoreFormat"
        static let autoTrack = "localAutoTrackEnabled"
    }

    @MainActor func export() throws -> LocalLibraryBackupPayload? {
        let defaults = UserDefaults.standard
        let manager = LocalLibraryManager.shared
        return LocalLibraryBackupPayload(
            entries: manager.entries,
            collections: manager.collections,
            customListNames: defaults.stringArray(forKey: Keys.customListNames) ?? [],
            individualSortPreferences: defaults.dictionary(forKey: Keys.sortPreferences) as? [String: Bool] ?? [:],
            localScoreFormat: defaults.string(forKey: Keys.scoreFormat),
            localAutoTrackEnabled: defaults.object(forKey: Keys.autoTrack) == nil
                ? nil
                : defaults.bool(forKey: Keys.autoTrack))
    }

    @MainActor func apply(_ payload: LocalLibraryBackupPayload) async throws -> [String] {
        let defaults = UserDefaults.standard
        LocalLibraryManager.shared.restore(entries: payload.entries,
                                           collections: payload.collections)
        defaults.set(payload.customListNames, forKey: Keys.customListNames)
        defaults.set(payload.individualSortPreferences, forKey: Keys.sortPreferences)
        // These two are read straight from UserDefaults (or via @AppStorage, which observes
        // it) at each use, so writing the key is enough — no published state to refresh.
        if let format = payload.localScoreFormat { defaults.set(format, forKey: Keys.scoreFormat) }
        if let autoTrack = payload.localAutoTrackEnabled { defaults.set(autoTrack, forKey: Keys.autoTrack) }
        return []
    }
}

// MARK: - Settings

struct SubtitleBackupPayload: Codable {
    var enabled: Bool
    var fontSize: Double
    /// Absent from backups made before it existed.
    var fontFamily: String?
    var shadowRadius: Double
    var backgroundEnabled: Bool
    /// Nil in backups from before the background could be styled.
    var backgroundRGB: [Double]?
    var backgroundOpacity: Double?
    var backgroundCornerRadius: Double?
    var bottomPadding: Double
    var delaySeconds: Double
    /// r, g, b, a. Nil when the user never picked a colour.
    var colorRGBA: [Double]?
}

struct SettingsBackupPayload: Codable {
    var bools: [String: Bool]
    var ints: [String: Int]
    var doubles: [String: Double]
    var strings: [String: String]
    var subtitles: SubtitleBackupPayload?
    /// Absent from backups made before any list was backed up.
    var stringLists: [String: [String]]?
}

/// Preferences, as an explicit allowlist rather than a dump of the UserDefaults domain —
/// a backup may be restored on different hardware, so device-local state stays out.
struct SettingsBackupSection: BackupSection {
    typealias Payload = SettingsBackupPayload
    static var id: String { BackupSectionID.settings }

    /// Deliberately excluded: `hasCompletedOnboarding` (a backup must not push a device
    /// back through onboarding, or skip it on one that never saw it),
    /// `hasRequestedDownloadNotifications` (a per-device permission prompt),
    /// `lastLandscapeOrientation`, `orientation`, `drawsBackground` (device/window local).
    /// `localScoreFormat` and `localAutoTrackEnabled` belong to the localLibrary section.
    static let boolKeys = [
        "aniListTrackingEnabled", "malTrackingEnabled", "simklTrackingEnabled", "dualSync",
        "autoDeleteWatched", "autoNextEpisode", "autoPickLastSearchResult", SearchViewModel.searchesTrackerKey, LibraryViewModel.includesMyLibraryKey,
        "autoPickLastStream", ModuleAutoMatch.enabledKey, "autoResumeDownloads", "autoSkipSegments",
        "backgroundDownloadsEnabled", "defaultReverseSort", "forceLandscape",
        "autoRotateForcedLandscape",
        "librarySortAscending", "playerLiquidGlass", "rateOnFinish", "playerSpatialAudio", "playerPlayInBackground",
        "readerLiquidGlass", "readerPageCurl", "readerPortraitOnly", "readerTapZones", "readerTapZonesReversed", "skipReWatchTracking", "useDefaultExtension",
        "dataSaverEnabled", "gooeyRefresh", DetailLayoutSetting.fullScreenKey, DetailLayoutSetting.fullScreenWideKey, DetailLayoutSetting.fullScreenPlayerKey, DetailLayoutSetting.playerMiddleButtonsKey, DetailLayoutSetting.newReaderKey, DetailLayoutSetting.scheduleCalendarKey, AppTab.hideLabelsKey, AppTab.minimizeKey,
        "discordPresenceEnabled", "discordShowsCover", "discordShowsDetails"
    ]

    static let intKeys = [
        "maxConcurrentDownloads", "playerSkipLong", "playerSkipShort", "speedBoostTolerance"
    ]

    static let doubleKeys = ["mangaAutoScrollSpeed", "novelAutoScrollSpeed", "watchedPercentage"]

    static let stringKeys = [
        "librarySortOrder", "libraryStatusOrder", "mangaReadingMode", "novelReadingMode", "novelReaderPrefs",
        "preferredQuality", "titleLanguagePriority", SyncTargets.key,
        DiscoverySource.choiceKey, DiscoverySource.kindKey, "playerHoldAction",
        AppTint.key, AppColorScheme.key, AppTab.orderKey, AppTab.hiddenKey, AppTab.launchKey,
        PullToRefreshStyle.key, "discordApplicationID"
    ]

    static let stringListKeys = [AniListMappingManager.manualTrackingKey, ModuleAutoMatch.orderKey]

    private enum SubtitleKeys {
        static let colorR = "subtitle.color.r"
        static let colorG = "subtitle.color.g"
        static let colorB = "subtitle.color.b"
        static let colorA = "subtitle.color.a"
    }

    @MainActor func export() throws -> SettingsBackupPayload? {
        let d = UserDefaults.standard
        // `object(forKey:)` gates each read so a key the user never set is omitted, and a
        // restore then leaves it unset instead of pinning it to a default.
        var bools: [String: Bool] = [:]
        for key in Self.boolKeys where d.object(forKey: key) != nil { bools[key] = d.bool(forKey: key) }
        var ints: [String: Int] = [:]
        for key in Self.intKeys where d.object(forKey: key) != nil { ints[key] = d.integer(forKey: key) }
        var doubles: [String: Double] = [:]
        for key in Self.doubleKeys where d.object(forKey: key) != nil { doubles[key] = d.double(forKey: key) }
        var strings: [String: String] = [:]
        for key in Self.stringKeys {
            if let value = d.string(forKey: key) { strings[key] = value }
        }
        var stringLists: [String: [String]] = [:]
        for key in Self.stringListKeys {
            if let value = d.stringArray(forKey: key) { stringLists[key] = value }
        }

        let subtitles = SubtitleSettingsManager.shared
        let background = SubtitleSettingsManager.rgb(subtitles.backgroundColor)
        let color: [Double]? = d.object(forKey: SubtitleKeys.colorR) == nil ? nil : [
            d.double(forKey: SubtitleKeys.colorR), d.double(forKey: SubtitleKeys.colorG),
            d.double(forKey: SubtitleKeys.colorB), d.double(forKey: SubtitleKeys.colorA)
        ]

        return SettingsBackupPayload(
            bools: bools,
            ints: ints,
            doubles: doubles,
            strings: strings,
            subtitles: SubtitleBackupPayload(
                enabled: subtitles.enabled,
                fontSize: subtitles.fontSize,
                fontFamily: subtitles.fontFamily,
                shadowRadius: subtitles.shadowRadius,
                backgroundEnabled: subtitles.backgroundEnabled,
                backgroundRGB: [background.0, background.1, background.2],
                backgroundOpacity: subtitles.backgroundOpacity,
                backgroundCornerRadius: subtitles.backgroundCornerRadius,
                bottomPadding: subtitles.bottomPadding,
                delaySeconds: subtitles.delaySeconds,
                colorRGBA: color),
            stringLists: stringLists)
    }

    @MainActor func apply(_ payload: SettingsBackupPayload) async throws -> [String] {
        let d = UserDefaults.standard
        for (key, value) in payload.bools where Self.boolKeys.contains(key) { d.set(value, forKey: key) }
        for (key, value) in payload.ints where Self.intKeys.contains(key) { d.set(value, forKey: key) }
        for (key, value) in payload.doubles where Self.doubleKeys.contains(key) { d.set(value, forKey: key) }
        for (key, value) in payload.strings where Self.stringKeys.contains(key) { d.set(value, forKey: key) }
        for (key, value) in payload.stringLists ?? [:] where Self.stringListKeys.contains(key) { d.set(value, forKey: key) }

        // A backup from before `syncTargets` carries only `dualSync`. Re-seed from it, or the
        // restored choice is ignored in favour of whatever set this device had.
        if payload.strings[SyncTargets.key] == nil, payload.bools[SyncTargets.legacyKey] != nil {
            d.removeObject(forKey: SyncTargets.key)
            SyncTargets.migrateIfNeeded(d)
        }

        // SubtitleSettingsManager persists through `didSet` on each published property, so
        // assigning the properties is both the refresh and the write. Writing its
        // UserDefaults keys directly would leave the published values stale — the same bug
        // BackupSection exists to avoid, in reverse.
        if let s = payload.subtitles {
            let manager = SubtitleSettingsManager.shared
            manager.enabled = s.enabled
            manager.fontSize = s.fontSize
            // Only a family this device has; otherwise the system font stays.
            if let family = s.fontFamily, family.isEmpty || SubtitleFonts.families.contains(family) {
                manager.fontFamily = family
            }
            manager.shadowRadius = s.shadowRadius
            manager.backgroundEnabled = s.backgroundEnabled
            if let c = s.backgroundRGB, c.count == 3 {
                manager.backgroundColor = Color(red: c[0], green: c[1], blue: c[2])
            }
            if let opacity = s.backgroundOpacity { manager.backgroundOpacity = opacity }
            if let radius = s.backgroundCornerRadius { manager.backgroundCornerRadius = radius }
            manager.bottomPadding = s.bottomPadding
            manager.delaySeconds = s.delaySeconds
            if let c = s.colorRGBA, c.count == 4 {
                manager.foregroundColor = Color(red: c[0], green: c[1], blue: c[2], opacity: c[3])
            }
        }
        return []
    }
}

// MARK: - Modules

struct ModulesBackupPayload: Codable {
    struct Entry: Codable {
        /// The manifest URL a restore re-fetches. Empty for a module installed from files,
        /// which travels whole in `definition` instead.
        var jsonUrl: String
        /// Recorded so a failed restore can name the module rather than just its URL.
        var sourceName: String
        /// `ModuleDefinition.id` is its `scriptUrl`; kept so `activeModuleId` can be matched.
        var scriptUrl: String
        /// The whole module, script included, for one installed from files or with a script
        /// edited in the app: re-fetching would lose it. Nil for the rest, and in older backups.
        var definition: ModuleDefinition?
    }

    var modules: [Entry]
    var activeModuleId: String?
    var lastUsedModuleId: String?
    /// Nil in older backups, which leaves the pins as they are.
    var pinnedModuleIds: [String]?
}

/// Installed modules, recorded by manifest URL and reinstalled by re-fetching.
struct ModulesBackupSection: BackupSection {
    typealias Payload = ModulesBackupPayload
    static var id: String { BackupSectionID.modules }

    private enum Keys {
        static let active = "activeModuleId"
        static let lastUsed = "lastUsedModuleId"
    }

    @MainActor func export() throws -> ModulesBackupPayload? {
        let d = UserDefaults.standard
        let entries = ModuleManager.shared.modules.compactMap { module -> ModulesBackupPayload.Entry? in
            let carriedWhole = module.isFromFile || module.isScriptEdited
            let jsonUrl = module.jsonUrl ?? ""
            guard carriedWhole || !jsonUrl.isEmpty else { return nil }
            return .init(jsonUrl: jsonUrl,
                         sourceName: module.sourceName,
                         scriptUrl: module.scriptUrl,
                         definition: carriedWhole ? module : nil)
        }
        return ModulesBackupPayload(modules: entries,
                                    activeModuleId: d.string(forKey: Keys.active),
                                    lastUsedModuleId: d.string(forKey: Keys.lastUsed),
                                    pinnedModuleIds: ModuleManager.shared.pinned.sorted())
    }

    @MainActor func apply(_ payload: ModulesBackupPayload) async throws -> [String] {
        let failedUrls = await ModuleManager.shared.restoreModules(
            jsonUrls: payload.modules.filter { $0.definition == nil }.map(\.jsonUrl),
            activeId: payload.activeModuleId)
        for case let module? in payload.modules.map(\.definition) {
            ModuleManager.shared.restoreWhole(module)
        }
        if let activeId = payload.activeModuleId,
           ModuleManager.shared.activeModule?.id != activeId,
           let module = ModuleManager.shared.modules.first(where: { $0.id == activeId }) {
            ModuleManager.shared.selectModule(module)
        }

        if let lastUsed = payload.lastUsedModuleId {
            UserDefaults.standard.set(lastUsed, forKey: Keys.lastUsed)
        }
        if let pinned = payload.pinnedModuleIds { ModuleManager.shared.setPinned(Set(pinned)) }

        // A module whose manifest is unreachable is a warning, not a section failure: the
        // rest of the modules did install, and the user can add the missing one by URL.
        return failedUrls.map { url in
            let name = payload.modules.first { $0.jsonUrl == url }?.sourceName ?? url
            return String(localized: "settings.couldnt_reinstall \(name) \(url)")
        }
    }
}
