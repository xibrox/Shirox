import XCTest
@testable import Shirox

final class ModuleGroupingTests: XCTestCase {
    private func module(_ name: String, type: String = "anime", jellyfin: Bool = false) throws -> ModuleDefinition {
        try JSONDecoder().decode(ModuleDefinition.self, from: Data("""
        {"sourceName":"\(name)","version":"1.0","scriptUrl":"\(name)","type":"\(type)","supportsJellyfin":\(jellyfin)}
        """.utf8))
    }

    private func modules() throws -> [ModuleDefinition] {
        [try module("A"), try module("M", type: "mangas"), try module("B"), try module("J", jellyfin: true), try module("C")]
    }

    func testEachModuleIsInOneGroupAndPinnedOnesComeFirst() throws {
        let groups = ModuleGrouping.groups(try modules(), pinned: ["B", "M"])
        XCTAssertEqual(groups.map(\.id), ["pinned", "shirox", "anime"])
        XCTAssertEqual(groups.map { $0.modules.map(\.id) }, [["M", "B"], ["J"], ["A", "C"]])
    }

    func testFilterByKindAndName() throws {
        XCTAssertEqual(ModuleGrouping.groups(try modules(), pinned: [], kind: .manga).flatMap(\.modules).map(\.id), ["M"])
        XCTAssertEqual(ModuleGrouping.groups(try modules(), pinned: [], query: " c ").flatMap(\.modules).map(\.id), ["C"])
    }

    func testNovelModulesAreTheirOwnKind() throws {
        let novel = try module("N", type: "novels")
        XCTAssertTrue(novel.isNovel && novel.hasChapters && !novel.isManga)
        XCTAssertEqual(ModuleGrouping.groups(try modules() + [novel], pinned: []).map(\.id), ["shirox", "anime", "manga", "novel"])
        // Not something an episode can be watched from.
        XCTAssertNil(AnimeModulePreference.pick(active: novel, modules: [novel]))
        XCTAssertTrue(ModuleGrouping.episodeSources([novel], pinned: []).isEmpty)
    }

    func testMovingInAGroupLeavesTheOthersInPlace() throws {
        let all = try modules()
        let anime = all.filter { $0.kind == .anime }
        let moved = ModuleGrouping.moving(all, in: anime, from: [0], to: 3)
        XCTAssertEqual(moved.map(\.id), ["B", "M", "C", "J", "A"])
    }

    func testEpisodesAreSearchedInAnimeModulesOnly() throws {
        XCTAssertEqual(ModuleGrouping.episodeSources(try modules(), pinned: ["C", "M"]).map(\.id), ["C", "A", "B"])
    }

    func testJellyfinIsAskedForTheShowWhenASeasonIsLookedFor() {
        XCTAssertEqual(JellyfinMatches.searchTerms(for: "Frieren: Beyond Journey's End Season 2"),
                       ["Frieren: Beyond Journey's End Season 2", "Frieren: Beyond Journey's End", "Frieren"])
        XCTAssertEqual(JellyfinMatches.searchTerms(for: "Vinland Saga 2nd Season"), ["Vinland Saga 2nd Season", "Vinland Saga"])
        XCTAssertEqual(JellyfinMatches.searchTerms(for: "Death Note"), ["Death Note"])
    }
}
