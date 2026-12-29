import Foundation

/// One anime in Simkl's catalog, as search and lookup return it.
struct SimklCatalogItem: Decodable, Equatable {
    let title: String?
    /// The title in romaji, when Simkl has an English one too.
    let titleRomaji: String?
    let year: Int?
    let poster: String?
    let type: String?
    let simklID: Int?
    /// Set instead of `simklID` on a title found through TMDB, whose poster is a whole address.
    var tmdbID: Int?

    init(title: String?, year: Int?, poster: String?, tmdbID: Int) {
        self.title = title
        titleRomaji = nil
        self.year = year
        self.poster = poster
        type = nil
        simklID = nil
        self.tmdbID = tmdbID
    }

    /// Simkl's documented image pattern for a poster fragment.
    static func posterURLString(_ fragment: String) -> String {
        "https://wsrv.nl/?url=https://simkl.in/posters/\(fragment)_m.webp&q=90"
    }

    var posterURL: URL? {
        poster.flatMap { URL(string: Self.posterURLString($0)) }
    }

    private enum CodingKeys: String, CodingKey { case title, title_en, en_title, year, poster, type, ids }
    private struct IDs: Decodable {
        let simkl: SimklLibraryService.FlexibleID?
        let simkl_id: SimklLibraryService.FlexibleID?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let own = try c.decodeIfPresent(String.self, forKey: .title)
        // An anime's own title is romaji for most; the English one has a field of its own, spelled
        // two ways between endpoints.
        let english = ((try? c.decodeIfPresent(String.self, forKey: .title_en)))
            ?? ((try? c.decodeIfPresent(String.self, forKey: .en_title)))
        titleRomaji = english == nil ? nil : own
        title = english ?? own
        year = try? c.decodeIfPresent(Int.self, forKey: .year)
        poster = try c.decodeIfPresent(String.self, forKey: .poster)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        // The docs spell it both ways, as they did for the other ids.
        let ids = try c.decodeIfPresent(IDs.self, forKey: .ids)
        simklID = ids?.simkl?.value ?? ids?.simkl_id?.value
    }
}

/// A TV show's or movie's catalog record, as the info page shows it.
struct SimklTitleDetails: Codable, Equatable {
    let simklID: Int
    let title: String
    let year: Int?
    let overview: String?
    let genres: [String]
    let runtime: Int?
    let poster: String?
    let fanart: String?
    /// TV: "airing", "ended" and the like; nil for movies.
    let status: String?
    let network: String?
    let certification: String?
    let totalEpisodes: Int?
    /// Simkl's community rating, out of 10.
    let rating: Double?

    var posterURL: String? { poster.map(SimklCatalogItem.posterURLString(_:)) }
    /// Simkl's 960×540 fanart — the size it names for a mobile hero.
    var fanartURL: String? { fanart.map { "https://wsrv.nl/?url=https://simkl.in/fanart/\($0)_mobile.webp&q=90" } }
}

extension SimklEpisode {
    /// Simkl's 210×118 still.
    var imageURL: String? { img.map { "https://wsrv.nl/?url=https://simkl.in/episodes/\($0)_c.webp&q=90" } }
}

/// `/tv/{id}` and `/movies/{id}` as Simkl sends them.
private struct SimklRawDetails: Decodable {
    struct IDs: Decodable { let simkl: SimklLibraryService.FlexibleID? }
    let title: String?
    let year: SimklLibraryService.FlexibleID?
    let ids: IDs?
    let overview: String?
    let genres: [String]?
    let runtime: SimklLibraryService.FlexibleID?
    let poster: String?
    let fanart: String?
    let status: String?
    let network: String?
    let certification: String?
    let total_episodes: Int?
    struct Ratings: Decodable {
        let simkl: SimklRawRatingSource?
    }
    let ratings: Ratings?
}

/// One source's score in `SimklRawDetails.ratings`.
private struct SimklRawRatingSource: Decodable { let rating: Double? }

/// One `/tv/episodes/{id}` item as Simkl sends it.
private struct SimklRawEpisode: Decodable {
    struct IDs: Decodable { let simkl_id: SimklLibraryService.FlexibleID? }
    let title: String?
    let season: Int?
    let episode: Int?
    let type: String?
    let aired: Bool?
    let img: String?
    let date: String?
    let description: String?
    let ids: IDs?
}

/// Simkl's catalog: search for the Tracking Links sheet and the Library's Shows and Movies, and
/// the free detail lookups.
///
/// Simkl: "Never call search before scrobbling or marking something watched … use search only
/// when you have no usable IDs at all: a title the user typed." Tracking never calls this.
@MainActor
enum SimklCatalog {
    static func search(_ query: String, kind: MediaKind = .anime) async throws -> [SimklCatalogItem] {
        if let remembered = rememberedSearch(query, kind: kind) { return remembered }
        let auth = SimklAuthManager.shared
        let (data, http) = try await auth.send {
            try auth.authorizedRequest(path: searchPath(for: kind), query: [
                URLQueryItem(name: "q", value: query),
                // The most Simkl gives; the request costs the same whatever it brings.
                URLQueryItem(name: "limit", value: "50")
            ])
        }
        guard (200...299).contains(http.statusCode) else {
            // The daily limit gets Simkl's own words — "resets at midnight US Eastern" — as the
            // Library's reads do; anything else stays a server error.
            let failure = SimklLibraryService.classify(status: http.statusCode, body: data,
                                                       retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
            throw SimklLibraryService.thrownError(for: failure, status: http.statusCode)
        }
        let results = try decodeSearch(data)
        rememberSearch(results, query: query, kind: kind)
        return results
    }

    nonisolated static func searchPath(for kind: MediaKind) -> String { "/search/\(kind.simklSearchPath)" }

    /// Every search is one request of the user's daily budget, so the same one in a session is
    /// answered from memory.
    private static var searches: [String: [SimklCatalogItem]] = [:]

    private static func searchKey(_ query: String, _ kind: MediaKind) -> String {
        "\(kind.rawValue)|\(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    static func rememberedSearch(_ query: String, kind: MediaKind) -> [SimklCatalogItem]? {
        searches[searchKey(query, kind)]
    }

    static func rememberSearch(_ results: [SimklCatalogItem], query: String, kind: MediaKind) {
        searches[searchKey(query, kind)] = results
    }

    /// Catalog lookup by Simkl id — edge-cached, free, and sent without Authorization.
    static func lookup(simklID: Int) async throws -> SimklCatalogItem? {
        try decodeLookup(try await catalogData(path: "/anime/\(simklID)"))
    }

    /// A show's or movie's details — free, edge-cached, sent without Authorization — saved on
    /// the device for the next visit.
    static func details(_ kind: MediaKind, simklID: Int) async throws -> SimklTitleDetails? {
        let details = try decodeDetails(try await catalogData(path: "/\(kind == .movie ? "movies" : "tv")/\(simklID)"))
        if let details { SimklCatalogCache.shared.store(details, kind: kind) }
        return details
    }

    /// A show's episode list: Simkl's copy when it answers, the saved one when it doesn't.
    static func loadEpisodes(simklID: Int) async throws -> [SimklEpisode] {
        do {
            let episodes = try decodeEpisodes(try await catalogData(path: "/tv/episodes/\(simklID)"))
            SimklCatalogCache.shared.store(episodes: episodes, simklID: simklID)
            return episodes
        } catch {
            if let saved = SimklCatalogCache.shared.episodes(simklID: simklID) { return saved }
            throw error
        }
    }

    private static func catalogData(path: String) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: SimklAuthManager.shared.catalogRequest(path: path))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw ProviderError.serverError(status) }
        return data
    }

    /// An unknown id comes back `200 []`, as for anime.
    nonisolated static func decodeDetails(_ data: Data) throws -> SimklTitleDetails? {
        guard let raw = try? JSONDecoder().decode(SimklRawDetails.self, from: data) else {
            _ = try JSONDecoder().decode([SimklRawDetails].self, from: data)
            return nil
        }
        guard let id = raw.ids?.simkl?.value, let title = raw.title else { return nil }
        return SimklTitleDetails(
            simklID: id, title: title, year: raw.year?.value, overview: raw.overview,
            genres: raw.genres ?? [], runtime: raw.runtime?.value, poster: raw.poster,
            fanart: raw.fanart, status: raw.status, network: raw.network,
            certification: raw.certification, totalEpisodes: raw.total_episodes,
            rating: raw.ratings?.simkl?.rating)
    }

    /// Specials carry `type: "special"` and no season or episode number.
    nonisolated static func decodeEpisodes(_ data: Data) throws -> [SimklEpisode] {
        try JSONDecoder().decode([SimklRawEpisode].self, from: data).map { raw in
            SimklEpisode(
                season: raw.season, episode: raw.episode, title: raw.title, aired: raw.aired ?? false,
                img: raw.img, date: raw.date,
                isSpecial: raw.type == "special" || raw.season == nil || raw.episode == nil,
                simklID: raw.ids?.simkl_id?.value ?? 0, overview: raw.description)
        }
    }

    nonisolated static func decodeSearch(_ data: Data) throws -> [SimklCatalogItem] {
        try JSONDecoder().decode([SimklCatalogItem].self, from: data)
    }

    /// A missing id comes back `200 []`, not a 404.
    nonisolated static func decodeLookup(_ data: Data) throws -> SimklCatalogItem? {
        if let item = try? JSONDecoder().decode(SimklCatalogItem.self, from: data) { return item }
        _ = try JSONDecoder().decode([SimklCatalogItem].self, from: data)
        return nil
    }

    /// An anime's ids — its AniList and MyAnimeList ones among them — from its free record.
    static func animeIDs(simklID: Int) async throws -> SimklDiscoverItem.IDs? {
        try decodeAnimeIDs(try await catalogData(path: "/anime/\(simklID)"))
    }

    /// `200 []` for an unknown id, as for every lookup.
    nonisolated static func decodeAnimeIDs(_ data: Data) throws -> SimklDiscoverItem.IDs? {
        struct RecordIDs: Decodable {
            let simkl: SimklLibraryService.FlexibleID?
            let simkl_id: SimklLibraryService.FlexibleID?
            let mal: SimklLibraryService.FlexibleID?
            let anilist: SimklLibraryService.FlexibleID?
        }
        struct Record: Decodable {
            let ids: RecordIDs?
        }
        guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
            _ = try JSONDecoder().decode([Record].self, from: data)
            return nil
        }
        guard let ids = record.ids, let simkl = ids.simkl?.value ?? ids.simkl_id?.value else { return nil }
        return SimklDiscoverItem.IDs(simkl: simkl, mal: ids.mal?.value, anilist: ids.anilist?.value)
    }

    // MARK: - Simkl id by tracker id

    private static let animeIDsKey = "com.shirox.simkl_anime_ids"
    /// Misses this session, so a title Simkl doesn't know isn't asked about on every visit.
    private static var unknownAnime: Set<String> = []

    nonisolated static func lookupKey(mal: Int?, anilist: Int?) -> String? {
        if let mal { return "mal:\(mal)" }
        return anilist.map { "anilist:\($0)" }
    }

    /// A remembered answer, without asking Simkl.
    static func cachedAnimeSimklID(mal: Int?, anilist: Int?) -> Int? {
        guard let key = lookupKey(mal: mal, anilist: anilist) else { return nil }
        return (UserDefaults.standard.dictionary(forKey: animeIDsKey) as? [String: Int])?[key]
    }

    /// An anime's Simkl id from its MyAnimeList or AniList id, through `/search/id` — which this
    /// client may only call signed in. Each answer is remembered, so a page asks once.
    static func animeSimklID(mal: Int?, anilist: Int?) async -> Int? {
        guard let key = lookupKey(mal: mal, anilist: anilist) else { return nil }
        if let known = cachedAnimeSimklID(mal: mal, anilist: anilist) { return known }
        let auth = SimklAuthManager.shared
        guard auth.isLoggedIn, !unknownAnime.contains(key) else { return nil }
        let query = mal.map { [URLQueryItem(name: "mal", value: String($0))] }
            ?? [URLQueryItem(name: "anilist", value: String(anilist ?? 0))]
        do {
            let (data, http) = try await auth.send { try auth.authorizedRequest(path: "/search/id", query: query) }
            guard (200...299).contains(http.statusCode) else { return nil }
            guard let id = decodeSearchID(data) else {
                unknownAnime.insert(key)
                return nil
            }
            var known = (UserDefaults.standard.dictionary(forKey: animeIDsKey) as? [String: Int]) ?? [:]
            known[key] = id
            UserDefaults.standard.set(known, forKey: animeIDsKey)
            return id
        } catch {
            Logger.shared.log("[Simkl] Looking up \(key) failed: \(error)", type: "Error")
            return nil
        }
    }

    /// `/search/id` answers with a list of matches (`[]` for none); a lone object is taken too.
    nonisolated static func decodeSearchID(_ data: Data) -> Int? {
        if let items = try? JSONDecoder().decode([SimklCatalogItem].self, from: data) {
            return items.lazy.compactMap(\.simklID).first
        }
        return (try? JSONDecoder().decode(SimklCatalogItem.self, from: data))?.simklID
    }
}
