import XCTest
@testable import Shirox

/// Downloading several episodes of a Simkl season from a module's list.
final class SeasonEpisodesTests: XCTestCase {
    private let secondSeason = ModuleSeasonNumbering(offset: 13, seasonCount: 3)

    private func list(_ numbers: [Double]) -> [EpisodeLink] {
        numbers.enumerated().map { EpisodeLink(number: $0.element, href: "e\($0.offset + 1)") }
    }

    func testAPageListingEverySeasonIsCutToTheSeason() {
        let expected = [EpisodeLink(number: 1, href: "e14"), EpisodeLink(number: 2, href: "e15"), EpisodeLink(number: 3, href: "e16")]
        // Numbered straight through, and starting over with each season.
        XCTAssertEqual(secondSeason.seasonEpisodes(in: list((1...18).map(Double.init))), expected)
        XCTAssertEqual(secondSeason.seasonEpisodes(in: list(((1...13).map { $0 } + (1...3).map { $0 }).map(Double.init))), expected)
    }

    func testTheSeasonsOwnPageKeepsItsNumbers() {
        XCTAssertEqual(secondSeason.seasonEpisodes(in: list([1, 2, 3])).map(\.number), [1, 2, 3])
    }

    func testTheSeasonsOwnPageGoingOnFromTheLastIsCountedBack() {
        XCTAssertEqual(secondSeason.seasonEpisodes(in: list([14, 15, 16])).map(\.number), [1, 2, 3])
    }

    func testFavouritePagesFollowOnWithoutGapsInEights() {
        // AniList refuses more than eight in one request; the first page came with the profile.
        XCTAssertEqual(AniListSocialService.favouritePages(batch: 0), 2...9)
        XCTAssertEqual(AniListSocialService.favouritePages(batch: 1), 10...17)
    }

    func testJellyfinDownloadsOfDifferentSeasonsDontShareATitle() {
        func episode(season: Int) -> JellyfinItem {
            JellyfinItem(id: "x", name: "Pilot", type: "Episode", indexNumber: 1, parentIndexNumber: season,
                         seriesName: "Show", seriesId: "s", runTimeTicks: nil, imageTags: nil, userData: nil)
        }
        XCTAssertEqual(Set([0, 1, 2].map { episode(season: $0).downloadTitle }).count, 3)
    }
}
