#if os(iOS) && !targetEnvironment(macCatalyst)
import UIKit
import SwiftUI
import XCTest
@testable import Shirox

final class FullScreenHomeTests: XCTestCase {
    func testPageIndexIsTheTitleCoveringMostOfTheScreen() {
        XCTAssertEqual(FullScreenHome.pageIndex(offset: 390, pageHeight: 800, count: 5), 0)
        XCTAssertEqual(FullScreenHome.pageIndex(offset: 410, pageHeight: 800, count: 5), 1)
        // Pulled past either end, and before there's a size or a title.
        XCTAssertEqual(FullScreenHome.pageIndex(offset: -300, pageHeight: 800, count: 5), 0)
        XCTAssertEqual(FullScreenHome.pageIndex(offset: 9000, pageHeight: 800, count: 5), 4)
        XCTAssertEqual(FullScreenHome.pageIndex(offset: 100, pageHeight: 0, count: 5), 0)
        XCTAssertEqual(FullScreenHome.pageIndex(offset: 0, pageHeight: 800, count: 0), 0)
    }

    func testTintTakesTheHueAndKeepsTextReadable() throws {
        let red = try XCTUnwrap(ArtworkTint(cgImage: image(.red)))
        XCTAssertEqual(red.accentHSB.x, 0, accuracy: 0.02)
        XCTAssertLessThanOrEqual(red.accentHSB.y, 0.5)
        XCTAssertEqual(red.accentHSB.z, 1)
        XCTAssertLessThanOrEqual(red.shadeHSB.z, 0.2)
    }

    func testGreyArtworkGetsAWhiteButton() throws {
        let grey = try XCTUnwrap(ArtworkTint(cgImage: image(.gray)))
        XCTAssertEqual(grey.accentHSB, [0, 0, 1])
    }

    private func image(_ colour: UIColor) throws -> CGImage {
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).image { context in
            colour.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        return try XCTUnwrap(drawn.cgImage)
    }

    /// The wall's columns: never level at a tile's edge, but level again after every pair.
    /// The wall's columns end level however many rows there are, and their edges never line up
    /// before that.
    func testPosterWallColumnsAreUnevenAndEndLevel() {
        func height(_ rows: Int, of total: Int, column: Int) -> CGFloat {
            (0..<rows).reduce(0) { $0 + PosterWall<Int, Int, EmptyView>.ratio(row: $1, column: column, rows: total) }
        }
        for total in 1...7 {
            XCTAssertEqual(height(total, of: total, column: 0), height(total, of: total, column: 1), accuracy: 0.001)
        }
        XCTAssertNotEqual(height(1, of: 4, column: 0), height(1, of: 4, column: 1), accuracy: 0.1)
    }

    /// A few titles still cover the screen: the large tile takes what the others leave.
    func testAShortWallFillsTheScreen() {
        typealias Wall = PosterWall<Int, Int, EmptyView>
        XCTAssertEqual(Wall.leadHeight(count: 1, width: 400, gap: 2, fillHeight: 850), 850)
        XCTAssertEqual(Wall.leadHeight(count: 2, width: 400, gap: 2, fillHeight: 850), 850 - 248 - 2, accuracy: 0.001)
        XCTAssertEqual(Wall.leadHeight(count: 9, width: 400, gap: 2, fillHeight: 850), 448, accuracy: 0.001)
        // Five columns on an iPad: a started row counts as a whole one.
        XCTAssertEqual(Wall.leadHeight(count: 3, width: 1_008, gap: 2, fillHeight: 1_000, columns: 5), 1_000 - 200 * 1.36 - 2, accuracy: 0.001)
        XCTAssertEqual(Wall.leadHeight(count: 40, width: 1_008, gap: 2, fillHeight: 1_000, columns: 5), 1_008 * 0.45, accuracy: 0.001)
    }

    /// A Pro Max on its side counts as wide. The pages under a landscape player turned into the old
    /// design for it, and the open show's page closed (reported).
    @MainActor
    func testAnIPhoneOnItsSideKeepsItsDesign() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        for size in [UserInterfaceSizeClass.compact, .regular] {
            XCTAssertTrue(DetailLayoutSetting.usesFullScreen(enabled: true, wide: false, horizontalSizeClass: size))
            XCTAssertTrue(DetailLayoutSetting.usesNewPages(enabled: true, horizontalSizeClass: size))
            XCTAssertFalse(DetailLayoutSetting.usesFullScreen(enabled: false, wide: true, horizontalSizeClass: size))
        }
    }

    func testOnlyTheNextListSlidesIn() {
        let ids = ["watching", "trending", "season"]
        XCTAssertTrue(ids.areBeside("season", "trending"))
        XCTAssertTrue(ids.areBeside("watching", "trending"))
        XCTAssertFalse(ids.areBeside("watching", "season"))
        XCTAssertFalse(ids.areBeside("watching", "watching"))
        XCTAssertFalse(ids.areBeside("watching", "gone"))
    }
}
#endif
