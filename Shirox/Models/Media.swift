import Foundation

enum ProviderType: String, Codable, CaseIterable, Hashable {
    case anilist
    case mal
    /// Write-side tracker: syncs libraries, serves no discovery, profile or social
    /// content. Deliberately absent from `userProviders` — it is not a browsing source.
    case simkl
    case local   // on-device-only title (module-scraped or imported file); never sign-in-able

    /// Providers a user can sign into. Use this for login / provider-selection UIs;
    /// `.local` is excluded because it has no account.
    static let userProviders: [ProviderType] = [.anilist, .mal]

    var displayName: String {
        switch self {
        case .anilist: return "AniList"
        case .mal: return "MyAnimeList"
        case .simkl: return "Simkl"
        case .local: return String(localized: "shared.local")
        }
    }

    var iconURL: String {
        switch self {
        case .anilist: return "https://anilist.co/img/icons/apple-touch-icon.png"
        case .mal: return "https://cdn.myanimelist.net/img/sp/icon/apple-touch-icon-256.png"
        case .simkl: return "https://simkl.com/apple-touch-icon.png"
        case .local: return ""   // no remote icon
        }
    }
}

struct Media: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: Int
    let idMal: Int?
    let provider: ProviderType
    var title: MediaTitle
    let coverImage: MediaCoverImage
    var bannerImage: String?
    let description: String?
    var episodes: Int?
    let status: String?
    let averageScore: Int?   // 0–100
    let genres: [String]?
    let season: String?
    let seasonYear: Int?
    var nextAiringEpisode: MediaAiringEpisode?
    let relations: MediaRelations?
    let type: String?
    let format: String?
    /// Minutes. Simkl shows and movies only.
    var runtime: Int?
    /// A Simkl show's TVDB series or movie's TVDB movie, for its logo. Anime reach TVDB through
    /// their AniList or MyAnimeList id instead.
    var tvdbID: Int?
    /// A Simkl show's or movie's TMDB record, for a logo TVDB doesn't have.
    var tmdbID: Int?

    var uniqueId: String {
        // A Simkl show or movie is keyed by Simkl id, and "simkl-52991" is already a Simkl anime
        // entry keyed by MyAnimeList id — so the kind goes in too.
        if let kind = simklTitleKind { return "simkl-\(kind.rawValue)-\(id)" }
        return "\(provider.rawValue)-\(id)"
    }

    var isManga: Bool { type == "MANGA" }

    func hash(into hasher: inout Hasher) { hasher.combine(uniqueId) }
    static func == (lhs: Media, rhs: Media) -> Bool { lhs.uniqueId == rhs.uniqueId }

    var plainDescription: String? {
        guard let desc = description else { return nil }
        return desc
            .replacingOccurrences(of: "<br><br>", with: "\n\n")
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var statusDisplay: String? {
        switch status {
        case "RELEASING", "currently_airing": return String(localized: "shared.airing")
        case "FINISHED", "finished_airing": return String(localized: "shared.finished")
        case "NOT_YET_RELEASED", "not_yet_aired": return String(localized: "shared.upcoming")
        case "CANCELLED": return String(localized: "shared.cancelled")
        case "HIATUS": return String(localized: "shared.hiatus")
        default: return status
        }
    }

    /// Episodes released so far, falling back to the announced total when none have aired.
    ///
    /// `nextAiringEpisode.episode - 1` is the aired count, and callers preferred it so an
    /// ongoing season doesn't advertise episodes nobody can watch yet. But it evaluates to 0
    /// for a season whose *first* episode hasn't aired, and the `?? episodes` chains this
    /// replaces treated that 0 as a real answer — the `??` never fired because the left side
    /// was non-nil. An announced-but-unaired season therefore reported 0 episodes: the detail
    /// page showed "Episode count not available" and the library entry synced as 0/0 even
    /// though AniList knew the full count. Only accept the aired count once it is positive.
    var airedOrAnnouncedEpisodes: Int? {
        if let aired = nextAiringEpisode.map({ $0.episode - 1 }), aired > 0 { return aired }
        return episodes
    }

    /// `type` of a Simkl TV show or movie, whose `id` is its Simkl id.
    static let simklTVType = "TV"
    static let simklMovieType = "MOVIE"
    /// `type` of an anime opened as a Simkl title — one without the id the app's anime page needs.
    static let simklAnimeType = "SIMKL_ANIME"

    /// A Simkl show's, movie's or Simkl-only anime's kind; nil for everything else, anime keyed by
    /// AniList or MyAnimeList included.
    var simklTitleKind: MediaKind? {
        guard provider == .simkl else { return nil }
        switch type {
        case Self.simklTVType:    return .tv
        case Self.simklMovieType: return .movie
        case Self.simklAnimeType: return .anime
        default:                  return nil
        }
    }

    /// Whether TVDB artwork applies. TVDB is reached through AniList and MyAnimeList anime ids;
    /// any other id — a Simkl show's, a module title's — would be looked up as an AniList one and
    /// find some other title's art.
    var usesTVDBArtwork: Bool { provider == .anilist || provider == .mal }

    /// Deterministic positive id for an on-device-only title, derived from a stable
    /// source key via FNV-1a (not Swift's per-launch-seeded hashValue), so the id and
    /// resulting uniqueId ("local-<id>") are reproducible across launches.
    static func localId(forKey key: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int(hash & 0x7FFF_FFFF_FFFF_FFFF)   // clear sign bit → positive
    }

    /// Builds a `.local` Media for a module-scraped or imported title.
    static func local(source: LocalSource, title: String, imageUrl: String?, episodes: Int?) -> Media {
        Media(
            id: localId(for: source, title: title), idMal: nil, provider: .local,
            title: MediaTitle(romaji: nil, english: title, native: nil),
            coverImage: MediaCoverImage(large: imageUrl, extraLarge: nil),
            bannerImage: nil, description: nil, episodes: episodes,
            status: nil, averageScore: nil, genres: nil,
            season: nil, seasonYear: nil, nextAiringEpisode: nil,
            relations: nil, type: nil, format: nil
        )
    }

    static func localId(for source: LocalSource, title: String) -> Int {
        switch source.kind {
        case .module:    return localId(forKey: "\(source.moduleId ?? "")|\(source.detailHref ?? title)")
        case .localFile: return localId(forKey: source.localImportName ?? title)
        }
    }

    /// Builds a `.local` manga Media (`type: "MANGA"`). `chapters` populates the
    /// `episodes` field, reused as the chapter-count unit for manga.
    static func localManga(source: LocalSource, title: String, imageUrl: String?, chapters: Int?) -> Media {
        let base = local(source: source, title: title, imageUrl: imageUrl, episodes: chapters)
        return Media(
            id: base.id, idMal: base.idMal, provider: base.provider,
            title: base.title, coverImage: base.coverImage,
            bannerImage: nil, description: nil, episodes: chapters,
            status: nil, averageScore: nil, genres: nil,
            season: nil, seasonYear: nil, nextAiringEpisode: nil,
            relations: nil, type: "MANGA", format: nil)
    }

    /// Returns the AniList/MAL ID of the parent or prequel anime, if known from relations.
    var parentAnimeId: Int? {
        guard let edges = relations?.edges else { return nil }
        // 1. Prefer explicit PARENT relation
        if let parent = edges.first(where: {
            $0.relationType == "PARENT" && ($0.node.type == nil || $0.node.type?.uppercased() == "ANIME")
        }) {
            return parent.node.id
        }
        // 2. Fall back to PREQUEL relation
        if let prequel = edges.first(where: {
            $0.relationType == "PREQUEL" && ($0.node.type == nil || $0.node.type?.uppercased() == "ANIME")
        }) {
            return prequel.node.id
        }
        return nil
    }
}

struct MediaTitle: Codable, Equatable, Hashable {
    let romaji: String?
    let english: String?
    let native: String?

    var displayTitle: String {
        let priority = UserDefaults.standard.string(forKey: "titleLanguagePriority") ?? "english,romaji,native"
        for lang in priority.components(separatedBy: ",") {
            switch lang {
            case "english": if let e = english, !e.isEmpty { return e }
            case "romaji":  if let r = romaji, !r.isEmpty { return r }
            case "native":  if let n = native, !n.isEmpty { return n }
            default: break
            }
        }
        return english ?? romaji ?? native ?? String(localized: "shared.unknown")
    }

    var searchTitle: String {
        let priority = UserDefaults.standard.string(forKey: "titleLanguagePriority") ?? "english,romaji,native"
        for lang in priority.components(separatedBy: ",") {
            switch lang {
            case "english": if let e = english, !e.isEmpty { return e }
            case "romaji":  if let r = romaji, !r.isEmpty { return r }
            case "native":  if let n = native, !n.isEmpty { return n }
            default: break
            }
        }
        return romaji ?? english ?? native ?? ""
    }
}

struct MediaCoverImage: Codable, Equatable, Hashable {
    let large: String?
    let extraLarge: String?
    /// The largest available art. For heroes and the full-screen poster viewer, where the
    /// image fills the screen and quality is the point.
    var best: String? { extraLarge ?? large }

    /// Art for a grid cell or a row thumbnail.
    ///
    /// Normally the same as `best`, but Data Saver flips the preference: AniList's `extraLarge`
    /// runs to roughly 1000×1500 and was being fetched to fill a cell a tenth that size, dozens
    /// at a time down the Home screen. `large` is a few hundred pixels across and a small
    /// fraction of the bytes, which is the difference between browsing costing megabytes and
    /// costing hundreds of them.
    var thumb: String? {
        DataSaver.isEnabled ? (large ?? extraLarge) : (extraLarge ?? large)
    }
}

struct MediaAiringEpisode: Codable, Equatable, Hashable {
    let episode: Int
}

struct MediaRelations: Codable, Equatable, Hashable {
    let edges: [MediaRelationEdge]
}

struct MediaRelationEdge: Codable, Identifiable, Equatable, Hashable {
    var id: Int { node.id }
    let relationType: String
    let node: Media

    func hash(into hasher: inout Hasher) { hasher.combine(relationType); hasher.combine(node.uniqueId) }
    static func == (lhs: MediaRelationEdge, rhs: MediaRelationEdge) -> Bool {
        lhs.relationType == rhs.relationType && lhs.node == rhs.node
    }

    var formattedRelation: String {
        relationType.replacingOccurrences(of: "_", with: " ").capitalized
    }
}
