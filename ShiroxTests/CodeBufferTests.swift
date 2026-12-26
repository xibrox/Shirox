import XCTest
@testable import Shirox

@MainActor
final class CodeBufferTests: XCTestCase {
    private func settled(_ buffer: CodeBuffer, after change: () -> Void) async {
        let before = buffer.revision
        change()
        for _ in 0..<200 where buffer.revision == before { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertGreaterThan(buffer.revision, before, "it never settled")
    }

    func testOpeningIsNotAnEditAndReplacingIs() async {
        let buffer = CodeBuffer()
        await settled(buffer) { buffer.open("let a = 1\nlet b = \"é\"") }
        XCTAssertFalse(buffer.isEdited)
        XCTAssertEqual(buffer.lines, 2)
        XCTAssertEqual(buffer.bytes, 22)
        await settled(buffer) { buffer.replace(with: "changed") }
        XCTAssertTrue(buffer.isEdited)
        XCTAssertEqual(buffer.text, "changed")
        await settled(buffer) { buffer.replace(with: "let a = 1\nlet b = \"é\"") }
        XCTAssertFalse(buffer.isEdited, "back to what was saved")
    }

    /// Only the colours on screen are drawn, also those of a comment that began far above.
    func testColoursAreCutToThePart() {
        let all: [(range: NSRange, kind: JavaScriptHighlighter.Kind)] = [
            (NSRange(location: 0, length: 4), .keyword), (NSRange(location: 10, length: 90), .comment),
            (NSRange(location: 100, length: 5), .number), (NSRange(location: 200, length: 5), .string)
        ]
        let part = CodeBuffer.colours(all, in: NSRange(location: 50, length: 60))
        XCTAssertEqual(part.map(\.range), [NSRange(location: 50, length: 50), NSRange(location: 100, length: 5)])
        XCTAssertEqual(part.map(\.kind), [.comment, .number])
        XCTAssertTrue(CodeBuffer.colours(all, in: NSRange(location: 300, length: 10)).isEmpty)
    }
}
