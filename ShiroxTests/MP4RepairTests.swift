import XCTest
@testable import Shirox

final class MP4RepairTests: XCTestCase {
    private func box(_ type: String, _ body: Data) -> Data {
        withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { Data($0) } + Data(type.utf8) + body
    }

    private func file(kind: Data) throws -> URL {
        let track = box("trak", box("tkhd", Data(count: 20)) + box("udta", box("name", Data("Forced".utf8)) + box("kind", kind)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mkv")
        try (box("ftyp", Data("isom".utf8)) + box("mdat", Data("kind".utf8)) + box("moov", track)).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testALabelWithoutItsVersionIsHiddenAndNothingElseChanges() throws {
        let url = try file(kind: Data("forced-subtitle".utf8))
        let before = try Data(contentsOf: url)
        let labels = MP4Repair.brokenLabels(in: url)
        XCTAssertEqual(labels.count, 1)
        try MP4Repair.hide(labels, in: url)
        XCTAssertEqual(MP4Repair.brokenLabels(in: url), [])
        let after = try Data(contentsOf: url)
        XCTAssertEqual(after.count, before.count)
        XCTAssertEqual(zip(before, after).filter { $0 != $1 }.count, 4)
    }

    func testAProperLabelAndOtherFilesAreLeftAlone() throws {
        XCTAssertEqual(MP4Repair.brokenLabels(in: try file(kind: Data(count: 4) + Data("urn:mpeg:dash:role:2011".utf8))), [])
        let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not a video".utf8).write(to: other)
        defer { try? FileManager.default.removeItem(at: other) }
        XCTAssertEqual(MP4Repair.brokenLabels(in: other), [])
    }
}
