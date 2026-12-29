import XCTest
@testable import Shirox

/// The Library lands on the list you left, per source and type.
final class LibraryListMemoryTests: XCTestCase {
    private let suite = "LibraryListMemoryTests"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private typealias Place = LibraryListMemory.Place

    func testEachSourceAndTypeRemembersItsOwnList() {
        LibraryListMemory.save(Place(status: .completed), for: .provider(.anilist), .anime, in: defaults)
        LibraryListMemory.save(Place(status: .paused), for: .provider(.anilist), .manga, in: defaults)
        LibraryListMemory.save(Place(status: .dropped), for: .provider(.mal), .anime, in: defaults)
        LibraryListMemory.save(Place(status: .planning), for: .simkl, .movie, in: defaults)

        XCTAssertEqual(LibraryListMemory.load(for: .provider(.anilist), .anime, in: defaults)?.status, .completed)
        XCTAssertEqual(LibraryListMemory.load(for: .provider(.anilist), .manga, in: defaults)?.status, .paused)
        XCTAssertEqual(LibraryListMemory.load(for: .provider(.mal), .anime, in: defaults)?.status, .dropped)
        XCTAssertEqual(LibraryListMemory.load(for: .simkl, .movie, in: defaults)?.status, .planning)
        XCTAssertNil(LibraryListMemory.load(for: .local, .anime, in: defaults))
    }

    func testACustomListIsRememberedToo() {
        LibraryListMemory.save(Place(status: .current, customList: "Favourites"), for: .local, .anime, in: defaults)
        XCTAssertEqual(LibraryListMemory.load(for: .local, .anime, in: defaults)?.customList, "Favourites")
    }

    /// A list the source can't show any more falls back to the default rather than an empty screen.
    func testAListTheSourceDoesNotHaveIsNotRestored() {
        XCTAssertNil(LibraryListMemory.restorable(Place(status: .current), source: .simkl, kind: .movie))
        XCTAssertNil(LibraryListMemory.restorable(Place(status: .repeating), source: .simkl, kind: .tv))
        XCTAssertEqual(LibraryListMemory.restorable(Place(status: .repeating), source: .provider(.anilist), kind: .anime),
                       Place(status: .repeating))
        XCTAssertNil(LibraryListMemory.restorable(nil, source: .local, kind: .anime))
    }

    func testAllIsRememberedAndPlacesFromBeforeItStillLoad() throws {
        LibraryListMemory.save(Place(status: .current, all: true), for: .local, .anime, in: defaults)
        XCTAssertEqual(LibraryListMemory.load(for: .local, .anime, in: defaults)?.all, true)
        let old = try JSONDecoder().decode(Place.self, from: Data(#"{"status":"PAUSED"}"#.utf8))
        XCTAssertEqual(old, Place(status: .paused))
    }

    /// Beside a service's list, only what the service doesn't have.
    func testMyLibraryAddsOnlyWhatTheServiceLacks() {
        func entry(_ id: Int, _ provider: ProviderType, mal: Int? = nil, _ title: String, type: String = "ANIME") -> LibraryEntry {
            let media = Media(id: id, idMal: mal, provider: provider, title: MediaTitle(romaji: title, english: nil, native: nil),
                              coverImage: MediaCoverImage(large: nil, extraLarge: nil), bannerImage: nil, description: nil,
                              episodes: nil, status: nil, averageScore: nil, genres: nil, season: nil, seasonYear: nil,
                              nextAiringEpisode: nil, relations: nil, type: type, format: nil)
            return LibraryEntry(id: id, media: media, status: .planning, progress: 0, score: 0, updatedAt: nil, customListName: nil,
                                timesRewatched: nil)
        }
        let service = [entry(10, .mal, "A"), entry(11, .mal, "B")]
        let mine = [entry(1, .anilist, mal: 10, "Other name"), entry(2, .local, "b"), entry(3, .anilist, "Only here"),
                    entry(4, .anilist, "Fool Night", type: "MANGA")]
        XCTAssertEqual(LibraryViewModel.missing(from: service, in: mine, kind: .anime).map(\.id), [3])
        XCTAssertEqual(LibraryViewModel.missing(from: service, in: mine, kind: .manga).map(\.id), [4])
        XCTAssertTrue(LibraryViewModel.missing(from: service, in: mine, kind: .movie).isEmpty)
        XCTAssertFalse(LibraryViewModel.isTracked(entry(5, .local, "Dahmer").media))
        XCTAssertFalse(LibraryViewModel.isTracked(entry(6, .simkl, "Breaking Bad").media))
        XCTAssertTrue(LibraryViewModel.isTracked(mine[0].media))
    }

    /// What a list beside the one showing has in it while it's swiped to.
    @MainActor
    func testAListHasItsOwnTitles() {
        func entry(_ id: Int, _ status: MediaListStatus, list: String? = nil) -> LibraryEntry {
            let media = Media(id: id, idMal: id, provider: .anilist, title: MediaTitle(romaji: "\(id)", english: nil, native: nil),
                              coverImage: MediaCoverImage(large: nil, extraLarge: nil), bannerImage: nil, description: nil,
                              episodes: nil, status: nil, averageScore: nil, genres: nil, season: nil, seasonYear: nil,
                              nextAiringEpisode: nil, relations: nil, type: nil, format: nil)
            return LibraryEntry(id: id, media: media, status: status, progress: 0, score: 0, updatedAt: nil, customListName: list,
                                timesRewatched: nil)
        }
        let all = [entry(1, .current), entry(2, .planning), entry(3, .current, list: "Best")]
        func ids(_ place: Place) -> [Int] {
            LibraryViewModel.entries(of: place, in: all, onDevice: [entry(4, .current)], isLocal: false).map(\.id)
        }
        XCTAssertEqual(ids(Place(status: .current)), [1, 4])
        XCTAssertEqual(ids(Place(status: .planning)), [2])
        XCTAssertEqual(ids(Place(status: .current, customList: "Best")), [3])
        XCTAssertEqual(ids(Place(status: .current, all: true)), [1, 2, 3])
    }
}
