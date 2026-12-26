import Foundation

@MainActor
final class JellyfinPlaybackCoordinator {
    static let shared = JellyfinPlaybackCoordinator()
    private init() {}

    /// The Jellyfin item id currently playing, read back from the player's stream URL so progress
    /// targets the right episode even after an in-player "Next Up" swap. Nil for non-Jellyfin streams.
    static func itemId(forStreamURL url: URL) -> String? {
        JellyfinURLParser.itemId(fromStreamURL: url, serverHost: JellyfinAuthManager.shared.serverURL?.host)
    }

    /// Stateful cursor for the in-player next-episode loader: caches the series' ordered episodes
    /// and tracks which one is current, advancing only when a swap actually succeeds.
    private final class NextEpisodeCursor {
        let seriesId: String
        var currentItemId: String
        var episodes: [JellyfinItem]?
        init(seriesId: String, currentItemId: String) {
            self.seriesId = seriesId
            self.currentItemId = currentItemId
        }
    }

    func play(item: JellyfinItem) async {
        do {
            let stream = try await stream(for: item)
            let resume = item.userData?.playbackPositionTicks.map { JellyfinTicks.seconds(fromTicks: $0) }
            let imageUrl = JellyfinService.shared.imageURL(for: item, maxHeight: 720)?.absoluteString ?? ""

            let context = PlayerContext(
                mediaTitle: item.seriesName ?? item.name,
                episodeNumber: item.indexNumber ?? 1,
                episodeTitle: item.type == "Episode" ? item.name : nil,
                imageUrl: imageUrl,
                aniListID: nil,
                malID: nil,
                // Not whichever module is in use now: this didn't come from it.
                moduleId: ModuleManager.shared.activeModule.flatMap { $0.isJellyfin ? $0.id : nil },
                totalEpisodes: nil,
                availableEpisodes: nil,
                isAiring: nil,
                resumeFrom: (resume ?? 0) > 1 ? resume : nil,
                detailHref: nil,
                // As its download keeps it, so the player finds that one again.
                episodeHref: item.id,
                streamTitle: nil,
                workingDetailHref: nil,
                thumbnailUrl: nil,
                isLocalPlayback: false,
                jellyfinItemId: item.id
            )

            JellyfinService.shared.reportStart(itemId: item.id, positionSeconds: resume ?? 0)

            let onWatchNext = makeWatchNextLoader(for: item)

            PlayerPresenter.shared.presentPlayer(stream: stream, context: context, onWatchNext: onWatchNext)
        } catch {
            Logger.shared.log("[Jellyfin] play failed: \(error)", type: "Error")
            ToastManager.shared.show(message: String(localized: "jellyfin.couldnt_reach_the_server_check"), type: .error)
        }
    }

    /// The copy on the device, or else the server's.
    private func stream(for item: JellyfinItem) async throws -> StreamResult {
        if let downloaded = await downloadedStream(for: item) { return downloaded }
        return StreamResult(title: item.displayTitle,
                            url: try await JellyfinService.shared.resolveStream(itemId: item.id), headers: [:])
    }

    /// The copy on the device, when it's been downloaded.
    private func downloadedStream(for item: JellyfinItem) async -> StreamResult? {
        #if os(tvOS)
        return nil
        #else
        guard let download = DownloadManager.shared.items.first(where: { $0.episodeHref == item.id && $0.state == .completed })
        else { return nil }
        return await DownloadManager.shared.getStream(for: download)
        #endif
    }

    #if !os(tvOS)
    /// Downloads episodes or a film from the server, in the order given.
    func download(_ items: [JellyfinItem]) async {
        for item in items {
            do {
                let url = try await JellyfinService.shared.resolveStream(itemId: item.id)
                let context = DownloadContext(
                    mediaTitle: item.downloadTitle,
                    episodeNumber: item.indexNumber ?? 1,
                    episodeTitle: item.type == "Episode" ? item.name : nil,
                    imageUrl: JellyfinService.shared.posterURL(for: item)?.absoluteString ?? "",
                    aniListID: nil, moduleId: nil, detailHref: nil,
                    episodeHref: item.id, streamTitle: "Jellyfin", totalEpisodes: nil)
                DownloadManager.shared.download(stream: StreamResult(title: "Jellyfin", url: url, headers: [:]),
                                                episodeHref: item.id, context: context)
            } catch {
                Logger.shared.log("[Jellyfin] download failed: \(error)", type: "Error")
                ToastManager.shared.show(
                    message: String(localized: "shared.download_failed \(item.downloadTitle) \(item.indexNumber ?? 1)"), type: .error)
            }
        }
    }
    #endif

    // MARK: - Next Up

    /// Builds the in-player "Next Up" loader for an episode (nil for movies / loose items).
    private func makeWatchNextLoader(for item: JellyfinItem) -> WatchNextLoader? {
        guard item.type == "Episode", let seriesId = item.seriesId else { return nil }
        let cursor = NextEpisodeCursor(seriesId: seriesId, currentItemId: item.id)
        return { [weak self] _ in
            guard let self else { return nil }
            return try await self.resolveNextEpisode(cursor: cursor)
        }
    }

    private func resolveNextEpisode(cursor: NextEpisodeCursor) async throws
        -> (streams: [StreamResult], episodeNumber: Int, episodeHref: String?)? {
        let episodes: [JellyfinItem]
        if let cached = cursor.episodes {
            episodes = cached
        } else {
            episodes = try await JellyfinService.shared.seriesEpisodes(seriesId: cursor.seriesId)
            cursor.episodes = episodes
        }
        guard let idx = episodes.firstIndex(where: { $0.id == cursor.currentItemId }),
              idx + 1 < episodes.count else { return nil }
        let next = episodes[idx + 1]
        let stream = try await stream(for: next)
        cursor.currentItemId = next.id   // commit only after the stream resolved
        return ([stream], next.indexNumber ?? (idx + 2), next.id)
    }
}
