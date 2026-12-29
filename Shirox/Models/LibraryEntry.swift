import SwiftUI

/// AniList list type. Anime lists and manga lists are separate collections.
enum MediaListType: String {
    case anime = "ANIME"
    case manga = "MANGA"
}

enum ScoreFormat: String, Codable {
    case point100        = "POINT_100"
    case point10Decimal  = "POINT_10_DECIMAL"
    case point10         = "POINT_10"
    case point5          = "POINT_5"
    case point3          = "POINT_3"

    var maxScore: Double {
        switch self {
        case .point100: return 100
        case .point10Decimal, .point10: return 10
        case .point5: return 5
        case .point3: return 3
        }
    }

    /// SF Symbol names for the 3-point scale, low → high.
    static let point3SymbolNames = ["hand.thumbsdown.fill", "minus", "hand.thumbsup.fill"]

    /// SF Symbol name for a 3-point score, or nil for other formats / unscored.
    /// The index is clamped so scores stored under a different scale never crash.
    func point3Symbol(for score: Double) -> String? {
        guard self == .point3, score > 0 else { return nil }
        let index = min(max(Int(score) - 1, 0), Self.point3SymbolNames.count - 1)
        return Self.point3SymbolNames[index]
    }

    func displayString(for score: Double) -> String {
        if score == 0 { return "—" }
        switch self {
        case .point100: return String(Int(score))
        case .point10Decimal: return score.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(score)) : String(format: "%.1f", score)
        case .point10: return String(Int(score))
        case .point5: return String(Int(score))
        // point3 renders as an SF Symbol face; use `scoreText(for:)` in views.
        case .point3: return ""
        }
    }

    // MARK: - Format-independent canonical scale (0–100)
    //
    // Local scores persist on a fixed 0–100 scale so switching the in-app score
    // format never destroys precision. `toCanonical`/`fromCanonical` round-trip
    // exactly within a format (e.g. 9.5 decimal → 95 → 9.5); coarse formats round.

    /// Maps a score in *this* format's display scale onto the 0–100 canonical
    /// scale. 0 (unscored) stays 0. Result is clamped to 0–100 so an out-of-range
    /// display value can never produce an out-of-range canonical.
    func toCanonical(_ display: Double) -> Double {
        guard display > 0 else { return 0 }
        let canonical: Double
        switch self {
        case .point100:                  canonical = display
        case .point10, .point10Decimal:  canonical = display * 10
        case .point5:                    canonical = display * 20
        case .point3:                    canonical = display * (100.0 / 3.0)
        }
        return min(max(canonical, 0), 100)
    }

    /// Maps a 0–100 canonical score back into *this* format's display scale,
    /// rounding/clamping so a real score never collapses to 0 (unscored).
    func fromCanonical(_ canonical: Double) -> Double {
        guard canonical > 0 else { return 0 }
        switch self {
        case .point100:       return min(max(canonical.rounded(), 1), 100)
        case .point10:        return min(max((canonical / 10).rounded(), 1), 10)
        case .point10Decimal: return min(max((canonical / 5).rounded() * 0.5, 0.5), 10)
        case .point5:         return min(max((canonical / 20).rounded(), 1), 5)
        case .point3:
            if canonical <= 100.0 / 3.0 { return 1 }
            if canonical <= 200.0 / 3.0 { return 2 }
            return 3
        }
    }
}

/// Distinguishes anime vs manga for library/UI branching (progress unit, labels).
enum MediaKind: String, Codable {
    case anime, manga
    /// Simkl's TV shows and movies — only the Simkl list has them.
    case tv, movie
}

enum MediaListStatus: String, Codable, CaseIterable, Identifiable {
    case current   = "CURRENT"
    case planning  = "PLANNING"
    case completed = "COMPLETED"
    case dropped   = "DROPPED"
    case paused    = "PAUSED"
    case repeating = "REPEATING"

    var id: String { rawValue }

    /// The dot that marks a followed title on the schedule, in the colours the trackers use.
    var color: Color {
        switch self {
        case .current, .repeating: return .green
        case .planning:  return .blue
        case .completed: return .purple
        case .paused:    return .orange
        case .dropped:   return .red
        }
    }

    var displayName: String {
        switch self {
        case .current:   return String(localized: "shared.watching")
        case .planning:  return String(localized: "shared.planning")
        case .completed: return String(localized: "shared.completed")
        case .dropped:   return String(localized: "shared.dropped")
        case .paused:    return String(localized: "shared.paused")
        case .repeating: return String(localized: "shared.rewatching")
        }
    }

    /// Media-aware label: "Reading"/"Rereading" for manga, else the anime label.
    func displayName(for kind: MediaKind) -> String {
        guard kind == .manga else { return displayName }
        switch self {
        case .current:   return String(localized: "shared.reading")
        case .repeating: return String(localized: "shared.rereading")
        default:         return displayName
        }
    }
}

struct LibraryEntry: Identifiable, Codable, Sendable {
    var id: Int           // provider's list entry id
    var media: Media      // provider-agnostic media
    var status: MediaListStatus
    var progress: Int     // episodes watched
    var score: Double     // display-scale value of the format it was last saved under
    var updatedAt: Int?   // Unix timestamp
    var customListName: String? // non-nil when entry belongs to a custom list
    var timesRewatched: Int?
    /// Local-library only: format-independent 0–100 score, so switching the
    /// in-app score format never loses precision. nil for provider entries.
    var scoreCanonical: Double?
    /// Non-nil for on-device-only titles (module-scraped / imported file); routes tap-to-open.
    /// nil for AniList/MAL-matched entries — existing persisted JSON decodes unchanged.
    var localSource: LocalSource?
    /// Hidden from your public AniList profile and activity feed. AniList-only; MyAnimeList has
    /// no equivalent, so it stays false there. JSON without it decodes too: see `init(from:)`.
    var isPrivate: Bool = false
    /// Your private note on this entry. AniList-only for now: MyAnimeList stores the same thing
    /// as `comments`, but reading it back needs its list `fields` parameter extended, which is
    /// not worth risking the whole library fetch on untested. Optional, so JSON without it still decodes.
    var notes: String?
    /// Simkl TV shows only: the episodes watched, by season. Optional, so saved JSON without it
    /// still decodes.
    var watchedEpisodes: [SimklSeasonWatch]?

    /// The score to show/edit in `format`. Local entries convert from their
    /// canonical value; provider entries fall back to `score` (their account
    /// format), so AniList/MAL behaviour is unchanged.
    func displayScore(in format: ScoreFormat) -> Double {
        if let scoreCanonical { return format.fromCanonical(scoreCanonical) }
        return score
    }

    /// A progress bar says something only for a title under way: none with nothing watched yet,
    /// and none on a finished or planned one, where it would be full or empty anyway.
    var showsProgressBar: Bool {
        progress > 0 && status != .completed && status != .planning
    }
}

// In an extension, so the struct keeps its memberwise initializer.
// swiftlint:disable:next no_grouping_extension
extension LibraryEntry {
    /// Written out for `isPrivate`: a default value doesn't make a missing key all right, so
    /// libraries and backups saved before it existed couldn't be read at all.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        media = try values.decode(Media.self, forKey: .media)
        status = try values.decode(MediaListStatus.self, forKey: .status)
        progress = try values.decode(Int.self, forKey: .progress)
        score = try values.decode(Double.self, forKey: .score)
        updatedAt = try values.decodeIfPresent(Int.self, forKey: .updatedAt)
        customListName = try values.decodeIfPresent(String.self, forKey: .customListName)
        timesRewatched = try values.decodeIfPresent(Int.self, forKey: .timesRewatched)
        scoreCanonical = try values.decodeIfPresent(Double.self, forKey: .scoreCanonical)
        localSource = try values.decodeIfPresent(LocalSource.self, forKey: .localSource)
        isPrivate = try values.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        notes = try values.decodeIfPresent(String.self, forKey: .notes)
        watchedEpisodes = try values.decodeIfPresent([SimklSeasonWatch].self, forKey: .watchedEpisodes)
    }
}

/// The parts of a list entry the editor shows beyond status, progress and score, read from the
/// service when the editor opens and written back only where they changed.
struct LibraryEntryExtras: Equatable, Sendable {
    /// Times watched or read through again.
    var repeats = 0
    var startedAt: Date?
    var completedAt: Date?
    /// AniList's custom lists, every one the account has, and whether the title is in each.
    /// MyAnimeList has none, so it stays empty there.
    var customLists: [CustomListMembership] = []

    struct CustomListMembership: Equatable, Identifiable, Sendable {
        let name: String
        var isMember: Bool
        var id: String { name }
    }

    /// A day as AniList's and MyAnimeList's dates hold it: year, month and day, no time.
    static func date(year: Int?, month: Int?, day: Int?) -> Date? {
        guard let year else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month ?? 1, day: day ?? 1))
    }

    /// "2026-10-09", MyAnimeList's form; nil for anything else.
    static func date(iso text: String?) -> Date? {
        guard let parts = text?.split(separator: "-").compactMap({ Int($0) }), let year = parts.first else { return nil }
        return date(year: year, month: parts.count > 1 ? parts[1] : nil, day: parts.count > 2 ? parts[2] : nil)
    }

    static func isoDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 1, c.day ?? 1)
    }

    static func sameDay(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return Calendar.current.isDate(a, inSameDayAs: b)
        default: return false
        }
    }
}
