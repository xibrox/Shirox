import XCTest
@testable import Shirox

/// Shows and movies found without a Simkl account.
final class SignedOutTitleSearchTests: XCTestCase {
    func testTMDBResultsBecomeCardsWithoutTheAnime() throws {
        let json = #"""
        {"results":[
          {"id":1396,"name":"Breaking Bad","first_air_date":"2008-01-20","poster_path":"/a.jpg","genre_ids":[18],"original_language":"en"},
          {"id":2,"name":"Frieren","genre_ids":[16,18],"original_language":"ja"},
          {"id":3,"name":"No date","first_air_date":"","poster_path":null}
        ]}
        """#
        let items = try SignedOutTitleSearch.decode(Data(json.utf8), kind: .tv)
        XCTAssertEqual(items.map(\.title), ["Breaking Bad", "No date"])
        XCTAssertEqual(items.map(\.year), [2008, nil])
        XCTAssertEqual(items.first?.tmdbID, 1396)
        let card = try XCTUnwrap(items.first.flatMap { SimklSearch.cardMedia($0, kind: .tv) })
        XCTAssertEqual(card.coverImage.large, "https://image.tmdb.org/t/p/w500/a.jpg")
        XCTAssertEqual(card.tmdbID, 1396)
        XCTAssertEqual(SimklSearch.outcome([(.tv, .success(items))]).sections.first?.items.count, 2)
    }

    func testTheSimklIDIsReadFromTheRedirect() {
        XCTAssertEqual(SignedOutTitleSearch.simklID(inPage: "https://simkl.com/tv/11121/breaking-bad?client_id=x"), 11_121)
        XCTAssertEqual(SignedOutTitleSearch.simklID(inPage: "https://simkl.com/movies/472214/inception"), 472_214)
        XCTAssertNil(SignedOutTitleSearch.simklID(inPage: "https://simkl.com/"))
    }
}
