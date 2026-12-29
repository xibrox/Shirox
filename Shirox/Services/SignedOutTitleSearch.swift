import Foundation

/// Search for shows and movies without a Simkl account. Simkl's own search answers only signed-in
/// users, but its catalogue is open to everyone: TMDB finds the title, and Simkl's redirect turns
/// TMDB's id into Simkl's, which opens the same page a signed-in search does.
enum SignedOutTitleSearch {
    /// Shows and movies from TMDB, and anime from the tracker Home would use.
    @MainActor static func run(_ query: String) async -> (outcome: SimklSearchOutcome, anime: [Media]) {
        async let shows = attempt { try await search(query, kind: .tv) }
        async let movies = attempt { try await search(query, kind: .movie) }
        async let anime = attempt { try await ProviderManager.shared.call { try await $0.search(query) } }
        let found = await anime
        var outcome = SimklSearch.outcome([(.tv, await shows), (.movie, await movies)])
        guard case .success(let media) = found else {
            outcome.failedKinds.insert(.anime, at: 0)
            return (outcome, [])
        }
        if !media.isEmpty, outcome.error != nil {
            outcome.error = nil
            outcome.failedKinds = [.tv, .movie]
        }
        return (outcome, media)
    }

    private static func attempt<T>(_ body: () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    private static func search(_ query: String, kind: MediaKind) async throws -> [SimklCatalogItem] {
        guard let key = TMDBLogoService.apiKey(in: Bundle.main.infoDictionary ?? [:]) else { throw ProviderError.unauthenticated }
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/\(kind == .movie ? "movie" : "tv")")
        components?.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "query", value: query),
                                  URLQueryItem(name: "include_adult", value: "false")]
        guard let url = components?.url else { throw URLError(.badURL) }
        let (data, response) = try await TMDBHosts.shared.send(URLRequest(url: url)) { try await URLSession.shared.data(for: $0) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ProviderError.serverError(status) }
        return try decode(data, kind: kind)
    }

    /// Japanese animation is left out: it's in the anime section, from the tracker.
    static func decode(_ data: Data, kind: MediaKind) throws -> [SimklCatalogItem] {
        struct Result: Decodable {
            let id: Int
            let title: String?
            let name: String?
            let release_date: String?
            let first_air_date: String?
            let poster_path: String?
            let genre_ids: [Int]?
            let original_language: String?
        }
        struct Page: Decodable { let results: [Result] }
        let animation = 16
        return try JSONDecoder().decode(Page.self, from: data).results
            .filter { !($0.original_language == "ja" && ($0.genre_ids ?? []).contains(animation)) }
            .map {
                SimklCatalogItem(title: $0.title ?? $0.name,
                                 year: ($0.release_date ?? $0.first_air_date).flatMap { Int($0.prefix(4)) },
                                 poster: $0.poster_path.map { "https://image.tmdb.org/t/p/w500\($0)" },
                                 tmdbID: $0.id)
            }
    }

    /// Simkl's id for a TMDB title, from where Simkl's redirect points; nil when it has no such title.
    static func simklID(tmdbID: Int, kind: MediaKind) async throws -> Int? {
        let request = await SimklAuthManager.shared.catalogRequest(path: "/redirect", query: [
            URLQueryItem(name: "to", value: "Simkl"), URLQueryItem(name: "tmdb", value: "\(tmdbID)"),
            URLQueryItem(name: "type", value: kind == .movie ? "movie" : "show")
        ])
        let (_, response) = try await URLSession.shared.data(for: request, delegate: StaysPut())
        guard let http = response as? HTTPURLResponse else { return nil }
        guard (300..<400).contains(http.statusCode) else { throw ProviderError.serverError(http.statusCode) }
        return http.value(forHTTPHeaderField: "Location").flatMap(simklID(inPage:))
    }

    /// The id in "https://simkl.com/tv/11121/breaking-bad?…".
    static func simklID(inPage address: String) -> Int? {
        guard let parts = URLComponents(string: address)?.path.split(separator: "/"), parts.count >= 2 else { return nil }
        return Int(parts[1])
    }

    /// Hands back the redirect itself: only where it points matters.
    private final class StaysPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
