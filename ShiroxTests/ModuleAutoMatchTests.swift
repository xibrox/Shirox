import XCTest
@testable import Shirox

/// Automatic Matching plays and tracks what it picks with nobody looking, so it takes only the show
/// itself.
final class ModuleAutoMatchTests: XCTestCase {
    private func pick(_ titles: [String], from found: [String]) -> ModuleAutoMatch.Pick<String>? {
        ModuleAutoMatch.pick(titles: titles, from: found) { $0 }
    }

    func testTakesTheShowAndNotOneLikeIt() {
        XCTAssertEqual(pick(["Naruto"], from: ["Naruto Shippuden", "Naruto"])?.item, "Naruto")
        XCTAssertNil(pick(["Naruto"], from: ["Naruto Shippuden", "Boruto"]))
        XCTAssertEqual(pick(["Naruto"], from: ["Naruto (Dub)"])?.item, "Naruto (Dub)")
    }

    func testALaterSeason() {
        let exact = pick(["Dr. Stone Season 2"], from: ["Dr. Stone", "Dr. Stone Season 2"])
        XCTAssertEqual(exact?.item, "Dr. Stone Season 2")
        XCTAssertEqual(exact?.needsLaterSeasons, false)
        let first = pick(["Dr. Stone Season 2"], from: ["Dr. Stone"])
        XCTAssertEqual(first?.item, "Dr. Stone")
        XCTAssertEqual(first?.needsLaterSeasons, true)
        XCTAssertNil(pick(["Dr. Stone"], from: ["Dr. Stone Season 2"]))
    }

    func testOtherNamesOfTheShowCount() {
        XCTAssertEqual(pick(["Attack on Titan", "Shingeki no Kyojin"], from: ["Shingeki no Kyojin"])?.item,
                       "Shingeki no Kyojin")
    }

    func testNothingToTryWhenItIsOff() {
        XCTAssertTrue(ModuleAutoMatch.modules(from: [], enabled: true, order: ["gone"]).isEmpty)
        XCTAssertTrue(ModuleAutoMatch.modules(from: [], enabled: false, order: ["a"]).isEmpty)
    }

    /// video.sibnet.ru's pages are in windows-1251; as an empty text a module found no video in them.
    func testAPageThatIsNotUTF8KeepsItsText() {
        let page = Data([0xC2, 0xE8, 0xE4]) + Data(#"player.src([{src: "/v/a/1.mp4"}])"#.utf8)
        XCTAssertTrue(JSEngine.bodyText(page).contains(#"src: "/v/a/1.mp4""#))
    }
}
