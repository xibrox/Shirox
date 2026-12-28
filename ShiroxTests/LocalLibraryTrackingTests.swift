import XCTest
@testable import Shirox

/// Unit tests for the local-library auto-track decision logic and synthetic `.local`
/// identity — the parts of "local library holds everything" that are pure and isolatable
/// from the disk-backed `LocalLibraryManager` singleton.
final class LocalLibraryTrackingTests: XCTestCase {

    // MARK: - mergedTracking: completion (the Gosick bug)

    /// Finishing the final episode of a finished show marks it Completed at N/N — the bug
    /// where the local entry stayed "Watching 22/24" after the show was completed.
    func testFinalEpisodeOfFinishedShowCompletes() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 22, existingStatus: .current,
            watchedEpisode: 24, totalEpisodes: 24, isAiring: false)
        XCTAssertEqual(result.progress, 24)
        XCTAssertEqual(result.status, .completed)
    }

    /// A mid-show episode keeps it Watching with progress raised to the watched episode.
    func testMidShowStaysWatching() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 5, existingStatus: .current,
            watchedEpisode: 12, totalEpisodes: 24, isAiring: false)
        XCTAssertEqual(result.progress, 12)
        XCTAssertEqual(result.status, .current)
    }

    /// An airing show is never auto-completed even when the watched episode reaches the
    /// currently-aired count (more episodes are still coming).
    func testAiringShowNeverCompletes() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 11, existingStatus: .current,
            watchedEpisode: 12, totalEpisodes: 12, isAiring: true)
        XCTAssertEqual(result.progress, 12)
        XCTAssertEqual(result.status, .current)
    }

    /// Unknown total episodes can never complete (we don't know the final episode).
    func testUnknownTotalNeverCompletes() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 3, existingStatus: .current,
            watchedEpisode: 4, totalEpisodes: nil, isAiring: false)
        XCTAssertEqual(result.status, .current)
    }

    // MARK: - mergedTracking: status transitions

    /// Watching the first episode promotes a Planning entry to Watching.
    func testPlanningPromotesToWatching() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 0, existingStatus: .planning,
            watchedEpisode: 1, totalEpisodes: 12, isAiring: false)
        XCTAssertEqual(result.progress, 1)
        XCTAssertEqual(result.status, .current)
    }

    /// An already-Completed entry is never demoted by a later (e.g. rewatch) event.
    func testCompletedIsNeverDemoted() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 24, existingStatus: .completed,
            watchedEpisode: 1, totalEpisodes: 24, isAiring: false)
        XCTAssertEqual(result.status, .completed)
    }

    /// A manually-chosen status (Paused/Dropped) is preserved by auto-track.
    /// A title being rewatched on AniList stayed "Watching" in the on-device library, because
    /// the merge only knew how to promote to Watching.
    func testRemoteRewatchKeepsLocalRewatching() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 12, existingStatus: .current,
            watchedEpisode: 3, totalEpisodes: 12, isAiring: false, remoteStatus: .repeating)
        XCTAssertEqual(result.status, .repeating)
        XCTAssertEqual(result.progress, 3)
        let fresh = LocalLibraryManager.mergedTracking(
            existingProgress: nil, existingStatus: nil,
            watchedEpisode: 1, totalEpisodes: 12, isAiring: false, remoteStatus: .repeating)
        XCTAssertEqual(fresh.status, .repeating)
        let finale = LocalLibraryManager.mergedTracking(
            existingProgress: 11, existingStatus: .repeating,
            watchedEpisode: 12, totalEpisodes: 12, isAiring: false)
        XCTAssertEqual(finale.status, .completed)
    }

    func testManualStatusPreserved() {
        let paused = LocalLibraryManager.mergedTracking(
            existingProgress: 3, existingStatus: .paused,
            watchedEpisode: 4, totalEpisodes: 24, isAiring: false)
        XCTAssertEqual(paused.status, .paused)
        XCTAssertEqual(paused.progress, 4)
    }

    /// Progress is monotonic — a lower watched episode never lowers stored progress.
    func testProgressNeverDecreases() {
        let result = LocalLibraryManager.mergedTracking(
            existingProgress: 10, existingStatus: .current,
            watchedEpisode: 4, totalEpisodes: 24, isAiring: false)
        XCTAssertEqual(result.progress, 10)
    }

    /// A brand-new entry (nil existing) starts Watching, or Completed if it's the finale.
    func testNewEntryStartsWatchingOrCompleted() {
        let watching = LocalLibraryManager.mergedTracking(
            existingProgress: nil, existingStatus: nil,
            watchedEpisode: 1, totalEpisodes: 12, isAiring: false)
        XCTAssertEqual(watching.progress, 1)
        XCTAssertEqual(watching.status, .current)

        let completed = LocalLibraryManager.mergedTracking(
            existingProgress: nil, existingStatus: nil,
            watchedEpisode: 12, totalEpisodes: 12, isAiring: false)
        XCTAssertEqual(completed.status, .completed)
    }

    // MARK: - Synthetic .local identity

    /// The same module source key always produces the same id (stable across launches).
    func testLocalIdIsDeterministic() {
        let key = "module-x|/anime/foo"
        XCTAssertEqual(Media.localId(forKey: key), Media.localId(forKey: key))
    }

    /// Different source keys produce different ids.
    func testLocalIdDiffersByKey() {
        XCTAssertNotEqual(Media.localId(forKey: "a|/one"), Media.localId(forKey: "b|/two"))
    }

    /// Ids are always positive (the uniqueId / Identifiable must be stable and well-formed).
    func testLocalIdIsPositive() {
        for key in ["", "module|/href", "a very long key with spaces", "🎬|/x"] {
            XCTAssertGreaterThanOrEqual(Media.localId(forKey: key), 0)
        }
    }

    /// A `.local` module Media is keyed on moduleId + href and uniqueId is "local-<id>".
    func testLocalMediaUniqueId() {
        let source = LocalSource(kind: .module, moduleId: "mod1",
                                 detailHref: "/anime/123", localImportName: nil)
        let media = Media.local(source: source, title: "Foo", imageUrl: nil, episodes: 12) // i18n-ignore: test fixture
        XCTAssertEqual(media.provider, .local)
        XCTAssertTrue(media.uniqueId.hasPrefix("local-"))
        // Same source → same identity.
        let media2 = Media.local(source: source, title: "Foo (renamed)", imageUrl: "x", episodes: 24) // i18n-ignore: test fixture
        XCTAssertEqual(media.uniqueId, media2.uniqueId)
    }

    /// A local-file Media is keyed on its import filename.
    func testLocalFileMediaKeyedByImportName() {
        let a = Media.local(source: LocalSource(kind: .localFile, moduleId: nil, detailHref: nil,
                                                localImportName: "movie.mkv"),
                            title: "Movie", imageUrl: nil, episodes: nil) // i18n-ignore: test fixture
        let b = Media.local(source: LocalSource(kind: .localFile, moduleId: nil, detailHref: nil,
                                                localImportName: "other.mkv"),
                            title: "Movie", imageUrl: nil, episodes: nil) // i18n-ignore: test fixture
        XCTAssertNotEqual(a.uniqueId, b.uniqueId)
    }

    // MARK: - remoteTrackDecision: rewatch / REPEATING preservation

    /// THE BUG: an entry already REPEATING (rewatching) on AniList/MAL must stay REPEATING when
    /// the next episode is auto-tracked — it was being demoted to CURRENT ("watching").
    func testRepeatingStaysRepeatingMidRewatch() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .repeating, currentProgress: 3,
            watchedEpisode: 4, totalEpisodes: 12, isCompleted: false, skipRewatch: true)
        XCTAssertEqual(d, .write(status: .repeating, progress: 4, incrementRepeat: false))
    }

    /// Finishing the final episode of a rewatch completes the entry — without a second bump,
    /// since the rewatch was already counted when it started.
    func testRepeatingFinaleCompletesWithoutCountingTwice() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .repeating, currentProgress: 11,
            watchedEpisode: 12, totalEpisodes: 12, isCompleted: true, skipRewatch: true)
        XCTAssertEqual(d, .write(status: .completed, progress: 12, incrementRepeat: false))
    }

    /// Re-watching an episode at/under tracked progress is skipped (no redundant write) while
    /// REPEATING, with "never reduce progress" on.
    func testRepeatingSkipsAlreadyTrackedEpisode() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .repeating, currentProgress: 5,
            watchedEpisode: 5, totalEpisodes: 12, isCompleted: false, skipRewatch: true)
        XCTAssertEqual(d, .skip)
    }

    // MARK: - remoteTrackDecision: completed → rewatch start (existing behavior)

    /// A completed multi-episode entry begins a rewatch as REPEATING, and the rewatch is counted
    /// as it starts.
    func testCompletedMultiEpStartsRepeating() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .completed, currentProgress: 12,
            watchedEpisode: 1, totalEpisodes: 12, isCompleted: false, skipRewatch: false)
        XCTAssertEqual(d, .write(status: .repeating, progress: 1, incrementRepeat: true))
    }

    /// Only the finale of a completed show seen again: the show stays completed.
    func testCompletedFinaleAgainChangesNothing() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .completed, currentProgress: 12,
            watchedEpisode: 12, totalEpisodes: 12, isCompleted: true, skipRewatch: false)
        XCTAssertEqual(d, .skip)
    }

    /// A completed single-episode entry bumps the repeat count without a REPEATING phase.
    func testCompletedSingleEpIncrementsRepeat() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .completed, currentProgress: 1,
            watchedEpisode: 1, totalEpisodes: 1, isCompleted: true, skipRewatch: false)
        XCTAssertEqual(d, .write(status: .completed, progress: 1, incrementRepeat: true))
    }

    /// "Never reduce progress" guards against lowering progress within a watch — it does not stop
    /// a rewatch. Watching episode 6 of a completed show is a rewatch at 6, counted once.
    func testCompletedStartsRewatchEvenWithNeverReduceProgress() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .completed, currentProgress: 12,
            watchedEpisode: 6, totalEpisodes: 12, isCompleted: false, skipRewatch: true)
        XCTAssertEqual(d, .write(status: .repeating, progress: 6, incrementRepeat: true))
    }

    // MARK: - remoteTrackDecision: normal progress

    /// A normal in-progress entry advances CURRENT with raised progress.
    func testCurrentAdvancesWatching() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .current, currentProgress: 4,
            watchedEpisode: 5, totalEpisodes: 12, isCompleted: false, skipRewatch: true)
        XCTAssertEqual(d, .write(status: .current, progress: 5, incrementRepeat: false))
    }

    /// Reaching the finale of a first watch completes the entry.
    func testCurrentFinaleCompletes() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: .current, currentProgress: 11,
            watchedEpisode: 12, totalEpisodes: 12, isCompleted: true, skipRewatch: true)
        XCTAssertEqual(d, .write(status: .completed, progress: 12, incrementRepeat: false))
    }

    /// No existing remote entry starts a fresh CURRENT entry.
    func testNoEntryStartsWatching() {
        let d = ContinueWatchingManager.remoteTrackDecision(
            currentStatus: nil, currentProgress: 0,
            watchedEpisode: 1, totalEpisodes: 12, isCompleted: false, skipRewatch: true)
        XCTAssertEqual(d, .write(status: .current, progress: 1, incrementRepeat: false))
    }

    // MARK: - resolvedCollectionName: rename guard

    private func makeCollections() -> [LocalCollection] {
        [LocalCollection(id: UUID(), name: "Favorites"),
         LocalCollection(id: UUID(), name: "Movies")]
    }

    /// A valid new name is trimmed and returned.
    func testRenameTrimsWhitespace() {
        let cols = makeCollections()
        let resolved = LocalLibraryManager.resolvedCollectionName(
            in: cols, renaming: cols[0].id, to: "  Top Picks  ")
        XCTAssertEqual(resolved, "Top Picks")
    }

    /// An empty / whitespace-only name is rejected (no-op rename).
    func testRenameRejectsEmptyName() {
        let cols = makeCollections()
        XCTAssertNil(LocalLibraryManager.resolvedCollectionName(
            in: cols, renaming: cols[0].id, to: "   "))
    }

    /// Renaming onto a *different* collection's name (case-insensitive) is rejected.
    func testRenameRejectsCollisionWithOtherCollection() {
        let cols = makeCollections()
        XCTAssertNil(LocalLibraryManager.resolvedCollectionName(
            in: cols, renaming: cols[0].id, to: "movies"))
    }

    /// Keeping a collection's own name (any casing) is allowed.
    func testRenameAllowsOwnNameUnchanged() {
        let cols = makeCollections()
        let resolved = LocalLibraryManager.resolvedCollectionName(
            in: cols, renaming: cols[0].id, to: "favorites")
        XCTAssertEqual(resolved, "favorites")
    }

    // MARK: - Reading the file

    /// One title that can't be read leaves the others in place, and says something was left out.
    func testUnreadableTitleDoesNotEmptyTheLibrary() throws {
        let media = Media.local(source: LocalSource(kind: .module, moduleId: "m", detailHref: "/a", localImportName: nil),
                                title: "A", imageUrl: nil, episodes: 12)
        let entry = LibraryEntry(id: 1, media: media, status: .current, progress: 3, score: 0, updatedAt: nil,
                                 customListName: nil, timesRewatched: nil)
        let good = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        var bad = good
        bad["status"] = "FROM_A_NEWER_VERSION"
        let collection = try JSONSerialization.jsonObject(with: JSONEncoder().encode(LocalCollection(name: "C")))

        let mixed = LocalLibraryManager.read(try JSONSerialization.data(
            withJSONObject: ["entries": [bad, good], "collections": [collection]]))
        XCTAssertEqual(mixed.entries.map(\.progress), [3])
        XCTAssertEqual(mixed.collections.map(\.name), ["C"])
        XCTAssertFalse(mixed.isWhole)

        // Saved before entries could be private.
        var old = good
        old["isPrivate"] = nil
        old["notes"] = "kept"
        let entries = LocalLibraryManager.read(try JSONSerialization.data(
            withJSONObject: ["entries": [old], "collections": []])).entries
        XCTAssertEqual(entries.map(\.isPrivate), [false])
        XCTAssertEqual(entries.first?.notes, "kept")

        let whole = LocalLibraryManager.read(try JSONSerialization.data(
            withJSONObject: ["entries": [good], "collections": [collection]]))
        XCTAssertTrue(whole.isWhole)
        XCTAssertFalse(LocalLibraryManager.read(Data("cut off".utf8)).isWhole)
    }
}
