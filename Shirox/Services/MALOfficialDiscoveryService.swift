import Foundation

/// Discovery through MyAnimeList's own API rather than Jikan.
///
/// The app has always split its MyAnimeList access: the library reads and writes go to
/// `api.myanimelist.net` under OAuth, while everything a person browses — trending, the season,
/// the rankings, search — came from Jikan, the unofficial mirror of the same data. That was
/// invisible until Jikan went down, at which point the rankings behind three of the five Home
/// rows returned 504 from one host and an empty list from the other, and there was nothing to
/// fall back to.
///
/// The official API serves all of it, and needs only the client id the app already ships for
/// sign-in — no user token, so it works signed out exactly as Jikan did. Its ranking types line
/// up one-for-one with the Jikan filters that were being used, and it returns genres and themes
/// in a single list, which Jikan splits and the app had to reassemble.
///
/// Jikan is still needed for episode listings, which MyAnimeList's own API does not expose.
final class MALOfficialDiscoveryService {
    nonisolated(unsafe) static let shared = MALOfficialDiscoveryService()
    private init() {}

    private let base = URL(string: "https://api.myanimelist.net/v2")!

    /// The fields worth asking for. The API returns almost nothing by default, and every field
    /// is opt-in, so this list is what populates a card.
    private static let fields =
        "id,title,main_picture,synopsis,mean,genres,num_episodes,status,start_season,alternative_titles,broadcast"

    /// Ranking types, named as MyAnimeList names them.
    enum Ranking: String {
        case airing
        case byPopularity = "bypopularity"
        case all
    }

    // MARK: - Wire format

    private struct Page: Decodable {
        let data: [PageItem]
    }

    private struct PageItem: Decodable { let node: Node }

    struct Node: Decodable {
        let id: Int
        let title: String
        let main_picture: NodePicture?
        let synopsis: String?
        let mean: Double?
        let genres: [NodeNamed]?
        let num_episodes: Int?
        let status: String?
        let start_season: NodeSeason?
        let alternative_titles: NodeAlternativeTitles?
        let broadcast: NodeBroadcast?
    }

    struct NodePicture: Decodable { let medium: String?; let large: String? }
    struct NodeNamed: Decodable { let name: String }
    struct NodeAlternativeTitles: Decodable { let en: String?; let ja: String? }
    struct NodeSeason: Decodable { let year: Int?; let season: String? }

    struct NodeBroadcast: Decodable {
        let day_of_the_week: String?
        let start_time: String?
    }

    // MARK: - Requests

    /// This is the endpoint behind four of the five Home rows plus season/search, so a burst —
    /// Home alone fires it concurrently on every load — hits the same 429s AniList's discovery
    /// traffic does. `isRetryable`/`backoffNanos` are the pattern already proven for Jikan (see
    /// `MALDiscoveryService`); reused here rather than duplicated so both hosts back off the
    /// same way instead of one of them failing hard on the first rate limit.
    private func get(_ path: String, query: [URLQueryItem], attempt: Int = 1) async throws -> [Node] {
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        components.queryItems = query + [URLQueryItem(name: "fields", value: Self.fields)]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        // The public client id is enough for discovery; a user token is only needed for a
        // library. Sending it unconditionally keeps these rows working signed out.
        request.setValue(MALAuthManager.clientId, forHTTPHeaderField: "X-MAL-CLIENT-ID")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let status = http.statusCode
            if MALDiscoveryService.isRetryable(status), attempt < MALDiscoveryService.maxAttempts {
                Logger.shared.log("[MAL] \(status) on \(path) — retrying (attempt \(attempt + 1))", type: "Provider")
                try await Task.sleep(nanoseconds: MALDiscoveryService.backoffNanos(status: status, attempt: attempt))
                return try await get(path, query: query, attempt: attempt + 1)
            }
            throw ProviderError.serverError(status)
        }
        return try JSONDecoder().decode(Page.self, from: data).data.map(\.node)
    }

    func ranking(_ type: Ranking, limit: Int, offset: Int = 0) async throws -> [Node] {
        try await get("anime/ranking", query: [
            URLQueryItem(name: "ranking_type", value: type.rawValue),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ])
    }

    func season(year: Int, season: String, limit: Int, offset: Int = 0) async throws -> [Node] {
        try await get("anime/season/\(year)/\(season)", query: [
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ])
    }

    /// Last season's finished shows, most-listed first — MyAnimeList's side of the binge row.
    ///
    /// The API can't filter a season by airing status, but it hands back the whole season in one
    /// page sorted by popularity, so the filter happens here: still one request, where Jikan
    /// would have needed a page per 25 titles.
    func lastSeasonCompleted(now: Date = Date()) async throws -> [Node] {
        let previous = Self.previousSeason(now: now)
        let nodes = try await get("anime/season/\(previous.year)/\(previous.season)", query: [
            URLQueryItem(name: "sort", value: "anime_num_list_users"),
            URLQueryItem(name: "limit", value: "500")
        ])
        return Self.finished(nodes, year: previous.year, season: previous.season)
    }

    /// The titles that started in this season and have stopped airing — matching AniList's
    /// `season`/`status: FINISHED` pair, so a long show carried over from an earlier season
    /// doesn't land in the row just because it ended.
    static func finished(_ nodes: [Node], year: Int, season: String) -> [Node] {
        nodes.filter {
            $0.status == "finished_airing"
                && $0.start_season?.year == year
                && $0.start_season?.season == season
        }
    }

    func search(_ query: String, limit: Int, offset: Int = 0) async throws -> [Node] {
        try await get("anime", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ])
    }

    /// The next time a show broadcasts, from MyAnimeList's weekday-and-time pair.
    ///
    /// MyAnimeList doesn't publish per-episode timestamps the way AniList does — it gives a
    /// recurring slot, always in Japan Standard Time. Resolving it against JST and returning an
    /// absolute instant lets the calendar show it in the viewer's own timezone, which is the
    /// part that would otherwise be quietly wrong for everyone outside Japan.
    static func nextAiring(dayOfWeek: String, startTime: String, from now: Date = Date()) -> Date? {
        let weekdays = ["sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4,
                        "thursday": 5, "friday": 6, "saturday": 7]
        guard let weekday = weekdays[dayOfWeek.lowercased()],
              let tokyo = TimeZone(identifier: "Asia/Tokyo") else { return nil }

        let parts = startTime.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        var components = DateComponents()
        components.weekday = weekday
        components.hour = hour
        components.minute = minute
        return calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime)
    }

    /// Currently-airing shows with a known broadcast slot, as scheduled instants.
    func airingSchedule(within days: Int, limit: Int = 100) async throws -> [(node: Node, airsAt: Date)] {
        let airing = try await ranking(.airing, limit: limit)
        let now = Date()
        guard let horizon = Calendar.current.date(byAdding: .day, value: days, to: now) else { return [] }
        return airing.compactMap { node in
            guard let day = node.broadcast?.day_of_the_week,
                  let time = node.broadcast?.start_time,
                  let airsAt = Self.nextAiring(dayOfWeek: day, startTime: time, from: now),
                  airsAt <= horizon else { return nil }
            return (node, airsAt)
        }
        .sorted { $0.airsAt < $1.airsAt }
    }

    /// The season MyAnimeList is currently in, in the form its URLs expect.
    static func currentSeason(now: Date = Date()) -> (year: Int, season: String) {
        let calendar = Calendar.current
        let year = calendar.component(.year, from: now)
        switch calendar.component(.month, from: now) {
        case 1...3:  return (year, "winter")
        case 4...6:  return (year, "spring")
        case 7...9:  return (year, "summer")
        default:     return (year, "fall")
        }
    }

    /// The season before the current one; winter rolls back into the previous year's fall.
    static func previousSeason(now: Date = Date()) -> (year: Int, season: String) {
        let current = currentSeason(now: now)
        switch current.season {
        case "winter": return (current.year - 1, "fall")
        case "spring": return (current.year, "winter")
        case "summer": return (current.year, "spring")
        default:       return (current.year, "summer")
        }
    }

    // MARK: - Mapping

    func mapToMedia(_ node: Node) -> Media {
        Media(
            id: node.id,
            idMal: node.id,
            provider: .mal,
            title: MediaTitle(
                romaji: node.title,
                english: node.alternative_titles?.en?.isEmpty == false ? node.alternative_titles?.en : nil,
                native: node.alternative_titles?.ja
            ),
            coverImage: MediaCoverImage(
                large: node.main_picture?.medium,
                extraLarge: node.main_picture?.large
            ),
            bannerImage: nil,
            description: node.synopsis,
            episodes: node.num_episodes.flatMap { $0 > 0 ? $0 : nil },
            status: node.status,
            // `mean` is out of ten; the app's scale — and AniList's — is out of a hundred.
            averageScore: node.mean.map { Int(($0 * 10).rounded()) },
            genres: node.genres?.map(\.name),
            season: node.start_season?.season,
            seasonYear: node.start_season?.year,
            nextAiringEpisode: nil,
            relations: nil,
            type: "ANIME",
            format: nil
        )
    }
}
