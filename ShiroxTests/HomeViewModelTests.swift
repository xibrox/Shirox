import XCTest
@testable import Shirox

/// Home starting badly: with no connection yet, or an answer with nothing in it. Both used to
/// leave it empty until someone refreshed.
@MainActor
final class HomeViewModelTests: XCTestCase {

    private var cache: HomeCacheStore!

    override func setUp() async throws {
        if ProviderManager.shared.orderedProviders.isEmpty {
            ProviderManager.shared.setup(providers: [AniListProvider.shared, MALProvider.shared])
        }
        cache = HomeCacheStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    private func row(_ id: Int) -> [Media] {
        [Media(id: id, idMal: nil, provider: .anilist,
               title: MediaTitle(romaji: "Show", english: nil, native: nil),
               coverImage: MediaCoverImage(large: nil, extraLarge: nil),
               bannerImage: nil, description: nil, episodes: 12, status: nil, averageScore: nil, genres: nil,
               season: nil, seasonYear: nil, nextAiringEpisode: nil, relations: nil, type: nil, format: nil)]
    }

    private var full: HomeFeed {
        HomeFeed(trending: row(1), seasonal: row(2), lastSeason: row(3), popular: row(4), topRated: row(5))
    }
    private let empty = HomeFeed(trending: [], seasonal: [], lastSeason: [], popular: [], topRated: [])

    /// A model that gets `answers` in turn, the last one again and again.
    private func model(_ answers: [Result<HomeFeed, Error>]) -> (HomeViewModel, () -> Int) {
        var asked = 0
        let vm = HomeViewModel(fetch: {
            defer { asked += 1 }
            return try answers[min(asked, answers.count - 1)].get()
        }, cache: cache, pause: { _ in })
        return (vm, { asked })
    }

    func testAStartWithoutAConnectionLoadsOnceItIsBack() async {
        let offline = Result<HomeFeed, Error>.failure(URLError(.notConnectedToInternet))
        let (vm, asked) = model([offline, offline, .success(full)])
        await vm.loadUntilShown()
        XCTAssertEqual(vm.trending.map(\.id), [1])
        XCTAssertNil(vm.error)
        XCTAssertEqual(asked(), 3)
    }

    func testAnEmptyAnswerIsAskedForAgainAndNeverSaved() async {
        let (vm, _) = model([.success(empty), .success(full)])
        await vm.load()
        XCTAssertNotNil(vm.error, "an empty Home has to say so")
        XCTAssertNil(ProviderManager.shared.primary.flatMap { cache.snapshot(provider: $0.providerType) })
        await vm.loadUntilShown()
        XCTAssertEqual(vm.trending.map(\.id), [1])
    }

    func testARowMissingFromAnAnswerKeepsWhatItHad() async {
        let partial = HomeFeed(trending: row(9), seasonal: [], lastSeason: row(3), popular: row(4), topRated: row(5))
        let (vm, _) = model([.success(full), .success(partial)])
        await vm.load()
        await vm.reload()
        XCTAssertEqual(vm.trending.map(\.id), [9])
        XCTAssertEqual(vm.seasonal.map(\.id), [2])
    }

    func testLoadedOnceIsNotAskedForAgain() async {
        let (vm, asked) = model([.success(full)])
        await vm.loadUntilShown()
        await vm.loadUntilShown()
        XCTAssertEqual(asked(), 1)
    }
}
