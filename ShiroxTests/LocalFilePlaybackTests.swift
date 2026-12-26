import XCTest
@testable import Shirox

/// Files people open from their device, through the same steps as the app and into the real mpv
/// engine: other containers, wrong names, odd names and damaged files.
@MainActor
final class LocalFilePlaybackTests: XCTestCase {
    private enum Outcome: Equatable { case opened, failed, neither }

    private var folder: URL!
    private var imports: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("local-\(UUID().uuidString)", isDirectory: true)
        imports = folder.appendingPathComponent("imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Files that must open

    func testEveryKindOfFileOpensWhateverItsName() async throws {
        let mkv = try XCTUnwrap(Data(base64Encoded: Self.mkv, options: .ignoreUnknownCharacters))
        let mov = try XCTUnwrap(Data(base64Encoded: Self.mov, options: .ignoreUnknownCharacters))
        let mp4 = try await video()
        for (name, data) in [
            ("film.mkv", mkv), ("film.mov", mov), ("film.mp4", mp4),
            // Named as something they aren't, which many downloads are.
            ("really an mp4.mkv", mp4), ("really a matroska.mp4", mkv), ("really a mov.avi", mov), ("no extension", mp4),
            // Names that break a URL when it's built carelessly.
            ("[@Group] Film - Part 2 (2026) 100% #1?.mkv", mp4), ("Фильм 映画 é & more.mkv", mkv)
        ] {
            let result = await play(try file(name, data))
            XCTAssertEqual(result.outcome, .opened, name)
            XCTAssertEqual(result.duration, 2, accuracy: 0.2, name)
        }
    }

    /// The report behind `MP4Repair`: an MP4 named ".mkv" that VLC played and mpv wouldn't open.
    func testAFileWithABrokenLabelOpensOnceItWentThroughTheApp() async throws {
        let broken = Self.addingLabel(Data("forced-subtitle".utf8), to: try await video())
        let url = try file("film.mkv", broken)
        let untouched = await play(url)
        XCTAssertEqual(untouched.outcome, .failed, "mpv reads these by itself now: MP4Repair can go")

        let copy = LocalPlaybackCoordinator.openable(url, isOwnCopy: false, imports: imports)
        XCTAssertEqual(copy.deletingLastPathComponent().standardizedFileURL, imports.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: url), broken, "the user's own file was changed")
        let repaired = await play(copy)
        XCTAssertEqual(repaired.outcome, .opened)
        XCTAssertEqual(repaired.duration, 2, accuracy: 0.2)

        // Imported already: put right where it is, with no second copy of a film.
        XCTAssertEqual(LocalPlaybackCoordinator.openable(url, isOwnCopy: true, imports: imports), url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: imports.path).count, 1)
        let inPlace = await play(url)
        XCTAssertEqual(inPlace.outcome, .opened)
    }

    func testAFileWithNothingWrongIsNeitherCopiedNorChanged() async throws {
        let data = Self.addingLabel(Data(count: 4) + Data("urn:mpeg:dash:role:2011\0main\0".utf8), to: try await video())
        let url = try file("film.mp4", data)
        XCTAssertEqual(LocalPlaybackCoordinator.openable(url, isOwnCopy: false, imports: imports), url)
        XCTAssertEqual(try Data(contentsOf: url), data)
        let result = await play(url)
        XCTAssertEqual(result.outcome, .opened)
    }

    // MARK: Files that can't

    /// Each must end in an error the player can show, not in a crash or endless loading.
    func testDamagedFilesFailInsteadOfHanging() async throws {
        let mp4 = try await video()
        for (name, data) in [
            ("empty.mkv", Data()), ("text.mkv", Data("this is no video".utf8)),
            ("cut off.mp4", mp4.prefix(mp4.count / 2)), ("only the start.mp4", mp4.prefix(6))
        ] {
            let url = try file(name, data)
            XCTAssertEqual(LocalPlaybackCoordinator.openable(url, isOwnCopy: true, imports: imports), url, name)
            let result = await play(url)
            XCTAssertEqual(result.outcome, .failed, name)
        }
    }

    // MARK: Helpers

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func video() async throws -> Data {
        let url = try await TestVideo.make(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Data(contentsOf: url)
    }

    private func play(_ url: URL) async -> (outcome: Outcome, duration: Double) {
        let engine = MPVEngine(output: .none)
        defer { engine.stop() }
        engine.load(PlaybackSource(url: url))
        for _ in 0..<500 where !engine.isItemReady && !engine.isItemFailed {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        if engine.isItemFailed { return (.failed, 0) }
        return (engine.isItemReady ? .opened : .neither, engine.duration ?? 0)
    }

    /// `mp4` with a `kind` label in its first track. The index is at the end of these, so the
    /// pictures don't move.
    private static func addingLabel(_ body: Data, to mp4: Data) -> Data {
        var file = mp4
        let label = box("udta", box("kind", body))
        var chain: [Int] = []
        var range = 0..<file.count
        for name in ["moov", "trak"] {
            var start = range.lowerBound
            while String(data: file[start + 4..<start + 8], encoding: .isoLatin1) != name { start += size(at: start, in: file) }
            chain.append(start)
            range = start + 8..<start + size(at: start, in: file)
        }
        file.insert(contentsOf: label, at: range.upperBound)
        for start in chain {
            file.replaceSubrange(start..<start + 4, with: bigEndian(size(at: start, in: file) + label.count))
        }
        return file
    }

    private static func box(_ type: String, _ body: Data) -> Data {
        bigEndian(body.count + 8) + Data(type.utf8) + body
    }

    private static func bigEndian(_ number: Int) -> Data {
        withUnsafeBytes(of: UInt32(number).bigEndian) { Data($0) }
    }

    private static func size(at start: Int, in file: Data) -> Int {
        let size = file[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
        // A size of one says it's in the eight bytes after the name.
        return size == 1 ? file[start + 8..<start + 16].reduce(0) { $0 << 8 | Int($1) } : size
    }

    /// Two seconds of silence, as Matroska and as QuickTime.
    private static let mkv = """
        GkXfo6NChoEBQveBAULygQRC84EIQoKIbWF0cm9za2FCh4EEQoWBAhhTgGcBAAAAAAADWBFNm3TAv4SudU/ZTbuLU6uEFUmpZlOsgaFNu4tTq4
        QWVK5rU6yBzE27jFOrhBJUw2dTrIIBIU27jFOrhBxTu2tTrIIDPOwBAAAAAAAAUwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFUmpZqa/hDbaAxkq17GDD0JATYCETGF2ZldBhExhdmZEiY
        hAoLAAAAAAABZUrmvQv4RmeUxMrgEAAAAAAABB14EBc8WIAAAAAAAAAAGcgQAitZyDdW5kiIEAhoVBX0FBQ4OBAuGRn4EBtYhA1YiAAAAAAGJk
        gSBV7oEAY6KCE4gSVMNnu7+EsuqQjXNzsmPAi2PFiAAAAAAAAAABZ8ihRaOIRFVSQVRJT05Eh5MwMDowMDowMi4xMzYwMDAwMDAAH0O2dUHVv4
        To59zj54EAo4iBAACAANAAB6OIgQAugADQAAejiIEAXYAA0AAHo4iBAIuAANAAB6OIgQC6gADQAAejiIEA6IAA0AAHo4iBAReAANAAB6OIgQFF
        gADQAAejiIEBdIAA0AAHo4iBAaKAANAAB6OIgQHQgADQAAejiIEB/4AA0AAHo4iBAi2AANAAB6OIgQJcgADQAAejiIECioAA0AAHo4iBArmAAN
        AAB6OIgQLngADQAAejiIEDFYAA0AAHo4iBA0SAANAAB6OIgQNygADQAAejiIEDoYAA0AAHo4iBA8+AANAAB6OIgQP+gADQAAejiIEELIAA0AAH
        o4iBBFuAANAAB6OIgQSJgADQAAejiIEEt4AA0AAHo4iBBOaAANAAB6OIgQUUgADQAAejiIEFQ4AA0AAHo4iBBXGAANAAB6OIgQWggADQAAejiI
        EFzoAA0AAHo4iBBf2AANAAB6OIgQYrgADQAAejiIEGWYAA0AAHo4iBBoiAANAAB6OIgQa2gADQAAejiIEG5YAA0AAHo4iBBxOAANAAB6OIgQdC
        gADQAAejiIEHcIAA0AAHo4iBB56AANAAB6OIgQfNgADQAAejiIEH+4AA0AAHo4iBCCqAANAABxxTu2uXv4SVOwq7u4+zgQC3iveBAfGCAWHwgQ
        k=
        """
    private static let mov = """
        AAAAFGZ0eXBxdCAgAAACAHF0ICAAAAAId2lkZQAAAMBtZGF0ANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0A
        AHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA
        0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwDQAAcA0AAHANAABwAAAwptb292AAAAbG12aGQAAAAAAAAAAAAAAA
        AAAAPoAAAIWQABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAAACAAAClnRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAIWQAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAA
        AAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAACFkAAAAAAAEAAAAAAg5tZGlhAAAAIG1kaGQAAAAAAAAA
        AAAAAAAAAFYiAAC4AH//AAAAAAAtaGRscgAAAABtaGxyc291bgAAAAAAAAAAAAAAAAxTb3VuZEhhbmRsZXIAAAG5bWluZgAAABBzbWhkAAAAAA
        AAAAAAAAAsaGRscgAAAABkaGxydXJsIAAAAAAAAAAAAAAAAAtEYXRhSGFuZGxlcgAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAA
        AQAAAVFzdGJsAAAAt3N0c2QAAAAAAAAAAQAAAKdtcDRhAAAAAAAAAAEAAQAAAAAAAAABABD//gAAViIAAAAABAAAAAAAAAAAAAAAAAIAAABbd2
        F2ZQAAAAxmcm1hbXA0YQAAAAxtcDRhAAAAAAAAADNlc2RzAAAAAAOAgIAiAAEABICAgBRAFQAAAAAAArEAAAKxBYCAgAITiAaAgIABAgAAAAgA
        AAAAAAAAGGNoYW4AAAAAAGQAAQAAAAAAAAAAAAAAGHN0dHMAAAAAAAAAAQAAAC4AAAQAAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAAuAAAAAQAAAB
        RzdHN6AAAAAAAAAAQAAAAuAAAAFHN0Y28AAAAAAAAAAQAAACQAAAAac2dwZAEAAAByb2xsAAAAAgAAAAH//wAAABxzYmdwAAAAAHJvbGwAAAAB
        AAAALgAAAAE=
        """
}
