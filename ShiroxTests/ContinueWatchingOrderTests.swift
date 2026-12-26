import XCTest
@testable import Shirox

/// The order Continue Watching lists shows in.
final class ContinueWatchingOrderTests: XCTestCase {
    private func item(_ title: String, watched: Date, stream: String = "", episode: Int = 5, available: Int? = 12,
                      listUpdated: Date? = nil) -> ContinueWatchingItem {
        ContinueWatchingItem(
            id: UUID(), mediaTitle: title, episodeNumber: episode, episodeTitle: nil, imageUrl: "", streamUrl: stream,
            headers: nil, subtitle: nil, streamTitle: nil, aniListID: 1, malID: nil, moduleId: nil, detailHref: nil,
            watchedSeconds: stream.isEmpty ? 0 : 100, totalSeconds: stream.isEmpty ? 0 : 1000, totalEpisodes: 24,
            availableEpisodes: available, isAiring: true, lastWatchedAt: watched, thumbnailUrl: nil,
            aniListUpdatedAt: listUpdated.map { Int($0.timeIntervalSince1970) })
    }

    func testTheShowWatchedLastComesFirstAndCaughtUpOnesLast() {
        let now = Date()
        let items = [
            item("stopped long ago", watched: now.addingTimeInterval(-90_000), stream: "https://example.com/a"),
            item("caught up", watched: now, episode: 13),
            item("next episode waiting", watched: now.addingTimeInterval(-60)),
            item("watched elsewhere", watched: .distantPast, listUpdated: now.addingTimeInterval(-3_600))
        ]
        XCTAssertEqual(items.sorted(by: ContinueWatchingItem.comesBefore).map(\.mediaTitle),
                       ["next episode waiting", "watched elsewhere", "stopped long ago", "caught up"])
    }
}
