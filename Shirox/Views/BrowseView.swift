import SwiftUI

struct BrowseView: View {
    let category: BrowseCategory
    @StateObject private var vm: BrowseViewModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(category: BrowseCategory) {
        self.category = category
        _vm = StateObject(wrappedValue: BrowseViewModel(category: category))
    }

    private var columnCount: Int {
        #if os(iOS)
        return sizeClass == .regular ? 4 : 2
        #else
        return 4
        #endif
    }

    private var columns: [GridItem] {
        #if os(macOS)
        PosterGrid.columns
        #else
        Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
        #endif
    }

    var body: some View {
        Group {
            if vm.items.isEmpty && vm.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.items.isEmpty, let error = vm.error {
                ContentUnavailableView(
                    "common.couldnt_load",
                    systemImage: "wifi.slash",
                    description: Text(error)
                )
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("common.retry") { Task { await vm.retry() } }
                    }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(vm.items, id: \.uniqueId) { media in
                            CardLink {
                                AniListDetailView(mediaId: media.id, preloadedMedia: media)
                            } card: {
                                AniListCardView(media: media)
                            }
                            .contentShape(Rectangle())
                        }

                        // Infinite scroll sentinel
                        if vm.hasMore {
                            Color.clear
                                .frame(height: 1)
                                .onAppear { Task { await vm.loadMore() } }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)

                    if vm.isLoading && !vm.items.isEmpty {
                        ProgressView()
                            .padding(.bottom, 16)
                    }
                }
                .softScrollEdges()
                .gooeyRefreshable { await vm.retry() }
            }
        }
        .navigationTitle(category.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .task { await vm.loadMore() }
    }
}
