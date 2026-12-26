import SwiftUI

/// A whole Simkl list, from a Home row's "See all": the top 500 for trending and DVD, the whole
/// window for the calendar.
struct SimklListView: View {
    let list: SimklFeedList

    @State private var items: [Media] = []
    @State private var error: String?
    @State private var loading = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var columns: [GridItem] {
        #if os(macOS)
        return PosterGrid.columns
        #else
        #if os(iOS)
        let count = sizeClass == .regular ? 4 : 2
        #else
        let count = 4
        #endif
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
        #endif
    }

    var body: some View {
        Group {
            if items.isEmpty && loading {
                CardGridLoading()
            } else if items.isEmpty {
                ContentUnavailableView("common.couldnt_load", systemImage: "wifi.slash",
                                       description: Text(error ?? String(localized: "simkl.nothing_to_show_right_now")))
            } else {
                ScrollView {
                    CardGrid(columns: columns) {
                        ForEach(items, id: \.uniqueId) { media in
                            CardLink {
                                MediaDestination(media: media)
                            } card: {
                                AniListCardView(media: media)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .softScrollEdges()
            }
        }
        .fullScreenGrid(imageURL: items.first?.coverImage.thumb ?? "")
        .navigationTitle(list.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .task { await load() }
    }

    private func load() async {
        defer { loading = false }
        do {
            let raw = try await SimklFeedStore.shared.items(list, full: true)
            let prepared = await SimklDiscoverMedia.prepare(list, raw)
            items = SimklHomeRows.titles(list, prepared.items, today: SimklHomeRows.day(Date()),
                                         tracker: prepared.tracker, anilistForMAL: prepared.anilistForMAL)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
