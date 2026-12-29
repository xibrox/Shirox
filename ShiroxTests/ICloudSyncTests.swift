import XCTest
@testable import Shirox

/// Two devices and one iCloud: nothing either did may be lost.
@MainActor
final class ICloudSyncTests: XCTestCase {
    private final class Cloud: SyncStore {
        var values: [String: Data] = [:]
        var works = true
        func data(forKey key: String) -> Data? { values[key] }
        func set(_ data: Data?, forKey key: String) { values[key] = data }
        func synchronize() -> Bool { works }
    }

    /// A device with one part of the data, kept as the backup would write it.
    private final class Device {
        var data: JSONValue
        let file: URL
        var sync: ICloudSync!

        @MainActor init(_ cloud: Cloud, _ data: JSONValue) {
            self.data = data
            file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
            let section = AnyBackupSection(id: "test", export: { [unowned self] in self.data },
                                           apply: { [unowned self] in self.data = $0; return [] })
            sync = ICloudSync(store: cloud, sections: [section], stateURL: { [file] in file })
            sync.mayApply = { true }
        }

        deinit { try? FileManager.default.removeItem(at: file) }

        var titles: [Int: Double] {
            guard case .object(let object) = data, case .array(let items)? = object["entries"] else { return [:] }
            return Dictionary(uniqueKeysWithValues: items.compactMap { item in
                guard case .object(let entry) = item, case .number(let id)? = entry["mediaId"],
                      case .number(let episode)? = entry["episode"] else { return nil }
                return (Int("\(id)") ?? 0, Double("\(episode)") ?? 0)
            })
        }
    }

    /// `[title: (episode, time)]`
    private func library(_ titles: [Int: (Double, Double)]) -> JSONValue {
        .object(["entries": .array(titles.sorted { $0.key < $1.key }.map {
            .object(["mediaId": .number(Decimal($0.key)), "episode": .number(Decimal($0.value.0)), "updatedAt": .number(Decimal($0.value.1))])
        })])
    }

    /// Rounded in a Double: the title then no longer matched itself, and was added again.
    func testALongIdArrivesUnchanged() async throws {
        let id = 9_192_334_860_912_886_655
        let cloud = Cloud()
        let phone = Device(cloud, library([id: (7, 10)]))
        let mac = Device(cloud, library([id: (7, 10)]))
        await phone.sync.sync()
        await mac.sync.sync()
        mac.data = library([id: (8, 20)])
        await mac.sync.sync()
        await phone.sync.sync()
        XCTAssertEqual(phone.titles, [id: 8])
        XCTAssertEqual(mac.titles, [id: 8])
        struct Row: Codable, Equatable { var id: Int; var score: Double }
        let row = Row(id: id, score: 7.35)
        XCTAssertEqual(try JSONValue.encoding(row, using: JSONEncoder()).decoded(as: Row.self, using: JSONDecoder()), row)
    }

    func testCopiesWithARoundedIdBecomeOneAgain() {
        let source = LocalSource(kind: .module, moduleId: "https://example.com/m.js", detailHref: "/show/1", localImportName: nil)
        let media = Media.local(source: source, title: "Show", imageUrl: nil, episodes: 27) // i18n-ignore: test fixture
        var rounded = media
        rounded.id = Int("\(Decimal(string: "\(Double(media.id))") ?? 0)") ?? 0
        XCTAssertNotEqual(rounded.id, media.id)
        func entry(_ media: Media, _ progress: Int, _ time: Int, _ status: MediaListStatus) -> LibraryEntry {
            LibraryEntry(id: media.id, media: media, status: status, progress: progress, score: 0, updatedAt: time,
                         customListName: nil, timesRewatched: nil, localSource: source)
        }
        let list = LocalCollection(name: "Mine", mediaUniqueIds: [rounded.uniqueId])
        let (entries, collections) = LocalLibraryManager.repaired(
            [entry(media, 0, 30, .current), entry(rounded, 8, 20, .paused), entry(rounded, 7, 10, .current)], [list])
        XCTAssertEqual(entries.map(\.media.id), [media.id])
        XCTAssertEqual(entries.first?.progress, 8)
        XCTAssertEqual(entries.first?.status, .paused)
        XCTAssertEqual(collections.first?.mediaUniqueIds, [media.uniqueId])
    }

    func testBothDevicesEndUpWithEverythingAndTheLaterProgress() async {
        let cloud = Cloud()
        let phone = Device(cloud, library([1: (3, 10), 2: (1, 10)]))
        let tablet = Device(cloud, library([1: (5, 20), 3: (7, 10)]))
        await phone.sync.sync()
        await tablet.sync.sync()
        await phone.sync.sync()
        XCTAssertEqual(phone.titles, [1: 5, 2: 1, 3: 7])
        XCTAssertEqual(tablet.titles, phone.titles)
    }

    func testARemovedTitleIsRemovedEverywhereAndStaysAway() async {
        let cloud = Cloud()
        let phone = Device(cloud, library([1: (3, 10), 2: (1, 10)]))
        let tablet = Device(cloud, library([:]))
        await phone.sync.sync()
        await tablet.sync.sync()
        phone.data = library([2: (1, 10)])
        await phone.sync.sync()
        await tablet.sync.sync()
        await phone.sync.sync()
        XCTAssertEqual(tablet.titles, [2: 1])
        XCTAssertEqual(phone.titles, [2: 1])
    }

    func testTwoUploadsAtTheSameMomentLoseNothing() async {
        let cloud = Cloud()
        let phone = Device(cloud, library([1: (1, 10)]))
        let tablet = Device(cloud, library([:]))
        await phone.sync.sync()
        await tablet.sync.sync()
        let before = cloud.values
        phone.data = library([1: (1, 10), 2: (1, 20)])
        await phone.sync.sync()
        // The tablet hasn't heard of that, and its upload is the one iCloud keeps.
        cloud.values = before
        tablet.data = library([1: (1, 10), 3: (1, 20)])
        await tablet.sync.sync()
        await phone.sync.sync()
        await tablet.sync.sync()
        XCTAssertEqual(phone.titles, [1: 1, 2: 1, 3: 1], "The phone's own title isn't taken for a removed one")
        XCTAssertEqual(tablet.titles, phone.titles)
    }

    func testAnEmptyCloudNeverEmptiesADevice() async {
        let cloud = Cloud()
        let phone = Device(cloud, library([1: (3, 10)]))
        await phone.sync.sync()
        cloud.values = [:]
        await phone.sync.sync()
        XCTAssertEqual(phone.titles, [1: 3])
        XCTAssertEqual(cloud.values.count, 1)
    }

    func testNothingChangesUnderAPlayingVideo() async {
        let cloud = Cloud()
        let phone = Device(cloud, library([1: (3, 10)]))
        let tablet = Device(cloud, library([2: (1, 10)]))
        await phone.sync.sync()
        tablet.sync.mayApply = { false }
        await tablet.sync.sync()
        XCTAssertEqual(tablet.titles, [2: 1])
        tablet.data = library([2: (4, 30)])
        tablet.sync.mayApply = { true }
        await tablet.sync.sync()
        XCTAssertEqual(tablet.titles, [1: 3, 2: 4])
    }

    func testASyncWithNothingNewSendsNothing() async {
        let cloud = Cloud()
        let phone = Device(cloud, library([1: (3, 10), 2: (1, 30)]))
        let tablet = Device(cloud, library([:]))
        await phone.sync.sync()
        await tablet.sync.sync()
        let settled = cloud.values
        await phone.sync.sync()
        await tablet.sync.sync()
        XCTAssertEqual(cloud.values, settled)
    }

    func testWithoutICloudItSaysSo() async {
        let cloud = Cloud()
        cloud.works = false
        let phone = Device(cloud, library([1: (3, 10)]))
        await phone.sync.sync()
        XCTAssertEqual(phone.sync.status, .unavailable)
        XCTAssertTrue(cloud.values.isEmpty)
    }

    func testAModuleThatCouldNotBeFetchedIsNotNotedAsAgreed() {
        func modules(_ ids: [String]) -> JSONValue {
            .object(["modules": .array(ids.map { .object(["scriptUrl": .string($0)]) })])
        }
        let settled = ICloudSync.settledModules(after: modules(["a", "new"]), merged: modules(["a", "b"]), ancestor: nil)
        XCTAssertEqual(settled, modules(["a"]))
        XCTAssertEqual(SyncMerge.merge(base: settled, local: modules(["a"]), remote: modules(["a", "b"])), modules(["a", "b"]))
    }

    func testTheRealPartsComeOutTheSameTwice() throws {
        for section in BackupManager.defaultSections where section.id != BackupSectionID.accounts {
            guard let first = try section.export(), let second = try section.export() else { continue }
            let sorts = section.id == BackupSectionID.progress
            XCTAssertEqual(SyncMerge.canonical(first, sortsStrings: sorts), SyncMerge.canonical(second, sortsStrings: sorts), section.id)
        }
    }
}
