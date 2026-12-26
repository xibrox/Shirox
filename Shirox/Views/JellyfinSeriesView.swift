import SwiftUI

struct JellyfinSeriesView: View {
    let series: JellyfinItem

    @State private var seasons: [JellyfinItem] = []
    @State private var selectedSeason: JellyfinItem?
    @State private var episodes: [JellyfinItem] = []
    @State private var isLoading = false
    @State private var error: String?
    #if os(iOS)
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        page
            .task { await loadSeasons() }
    }

    @ViewBuilder private var page: some View {
        #if os(iOS)
        if DetailLayoutSetting.usesFullScreen(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass) {
            fullScreenPage
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundHidden()
                .modifier(DarkBars(isActive: true))
                .scrollAwareNavTitle(series.name)
        } else {
            listPage
        }
        #else
        listPage
        #endif
    }

    #if os(iOS)
    /// The episode to watch now: the one stopped in, else the first not seen yet.
    private var nextEpisode: JellyfinItem? {
        episodes.first { ($0.userData?.playedPercentage ?? 0) > 1 && $0.userData?.played != true }
            ?? episodes.first { $0.userData?.played != true }
            ?? episodes.first
    }

    private var fullScreenPage: some View {
        FullScreenDetail(
            title: series.name,
            imageURL: JellyfinService.shared.imageURL(for: series, maxHeight: 1_400)?.absoluteString ?? "",
            space: "jellyfinSeries"
        ) {
            if let next = nextEpisode {
                Button { play(next) } label: {
                    HStack(spacing: 10) {
                        IconView("play.fill").font(.system(size: 13, weight: .bold))
                        Text(next.indexNumber.map { String(localized: "detail.watch_ep \($0)") } ?? String(localized: "shared.play"))
                            .font(.system(size: 15, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .watchCapsule()
                }
                .pressable()
                .disabled(isLoading)
            }
        } content: {
            if !seasons.isEmpty {
                FullScreenTabs(tabs: seasons.enumerated().map { (id: $0.offset, title: $0.element.name) },
                               selection: Binding(get: { seasons.firstIndex { $0.id == selectedSeason?.id } ?? 0 },
                                                  set: { select(seasons[$0]) })) { EmptyView() }
            }
            if let error {
                HStack(spacing: 14) {
                    Text(error).foregroundStyle(.white.opacity(0.8))
                    Button("common.retry") { retry() }.font(.system(size: 15, weight: .bold))
                }
                .font(.system(size: 15, weight: .medium))
                .padding(.horizontal, FullScreenMetrics.margin)
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
            } else {
                episodeShelf
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    private var episodeShelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(episodes) { episode in
                    Button { play(episode) } label: {
                        JellyfinContinueCard(item: episode, onSeriesPage: true)
                            .frame(width: FullScreenMetrics.episodeCardWidth)
                    }
                    .pressable()
                }
            }
            .padding(.horizontal, FullScreenMetrics.margin)
        }
    }

    private func retry() {
        Task {
            if let selectedSeason { await loadEpisodes(selectedSeason) } else { await loadSeasons() }
        }
    }
    #endif

    private func play(_ episode: JellyfinItem) {
        Task { await JellyfinPlaybackCoordinator.shared.play(item: episode) }
    }

    private func select(_ season: JellyfinItem) {
        selectedSeason = season
        Task { await loadEpisodes(season) }
    }

    private var listPage: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if seasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(seasons) { season in
                                Button {
                                    select(season)
                                } label: {
                                    Text(season.name)
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(
                                            selectedSeason?.id == season.id
                                                ? Color.primary.opacity(0.15) : Color.secondary.opacity(0.1),
                                            in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if let error {
                    Text(error).font(.caption).foregroundStyle(.red).padding(.top, 40)
                } else {
                    ForEach(episodes) { ep in
                        Button { play(ep) } label: {
                            episodeRow(ep)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .softScrollEdges()
        .navigationTitle(series.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func episodeRow(_ ep: JellyfinItem) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(urlString: JellyfinService.shared.imageURL(for: ep, maxHeight: 160)?.absoluteString ?? "")
                .frame(width: 100, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(ep.indexNumber.map { "\($0). \(ep.name)" } ?? ep.name)
                    .font(.subheadline).lineLimit(2)
                if ep.userData?.played == true {
                    Label("detail.watched", icon: "checkmark.circle.fill")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            IconView("play.circle").foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func loadSeasons() async {
        isLoading = true; error = nil
        do {
            seasons = try await JellyfinService.shared.seasons(seriesId: series.id)
            if let first = seasons.first {
                selectedSeason = first
                await loadEpisodes(first)
            } else {
                isLoading = false
            }
        } catch {
            self.error = String(localized: "jellyfin.couldnt_load_seasons")
            isLoading = false
        }
    }

    private func loadEpisodes(_ season: JellyfinItem) async {
        isLoading = true; error = nil
        do {
            let loaded = try await JellyfinService.shared.episodes(seriesId: series.id, seasonId: season.id)
            // Another season was picked meanwhile; its own load goes on.
            guard selectedSeason?.id == season.id else { return }
            episodes = loaded
        } catch {
            guard selectedSeason?.id == season.id else { return }
            self.error = String(localized: "jellyfin.couldnt_load_episodes")
        }
        isLoading = false
    }
}
