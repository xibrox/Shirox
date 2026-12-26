import SwiftUI

struct JellyfinLibraryView: View {
    @ObservedObject private var auth = JellyfinAuthManager.shared

    @State private var query = ""
    @State private var items: [JellyfinItem] = []
    @State private var watching: [JellyfinItem] = []
    @State private var isLoading = false
    /// The server has more titles than the ones shown.
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var error: String?
    @State private var searchTask: Task<Void, Never>?
    @Environment(\.usesFullScreenGrid) private var isFullScreen

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                    .padding(.horizontal, 16)

                if !watching.isEmpty && query.isEmpty {
                    continueRow
                }

                if isLoading {
                    CardGridLoading()
                        .padding(.top, isFullScreen ? 0 : 40)
                } else if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .frame(maxWidth: .infinity).padding(.top, 40)
                        .padding(.horizontal, 16)
                } else {
                    if query.isEmpty && !watching.isEmpty {
                        Text("common.library")
                            .font(headingFont)
                            .padding(.top, 12)
                            .padding(.horizontal, 16)
                    }
                    grid
                }
            }
            .padding(.vertical, 16)
        }
        .softScrollEdges()
        .fullScreenGridGround(groundImageURL)
        .searchable(text: $query, prompt: String(localized: "library.search_your_jellyfin_library"))
        .onChangeOf(query) { _ in scheduleSearch() }
        .task { await loadInitial() }
    }

    private var headingFont: Font { isFullScreen ? .system(size: 22, weight: .heavy) : .headline }

    private var groundImageURL: String? {
        (watching.first ?? items.first).flatMap { JellyfinService.shared.imageURL(for: $0)?.absoluteString }
    }

    private var header: some View {
        HStack {
            Label(auth.serverName ?? "Jellyfin", icon: "server.rack")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button("library.disconnect") { auth.logout() }
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var continueRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("shared.continue_watching").font(headingFont)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(watching) { item in
                        Button { Task { await JellyfinPlaybackCoordinator.shared.play(item: item) } } label: {
                            JellyfinContinueCard(item: item)
                                .frame(width: isFullScreen ? 232 : 200)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var grid: some View {
        CardGrid(columns: columns) {
            ForEach(items) { item in
                JellyfinItemLink(item: item) { JellyfinPosterCard(item: item) }
                    .buttonStyle(.plain)
                    .onAppear { if item.id == items.last?.id { Task { await loadMore() } } }
            }
        }
    }

    /// The library comes a page at a time, the next as the last title shown comes up.
    private func loadMore() async {
        guard hasMore, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let shown = items
        guard let next = try? await JellyfinService.shared.items(
            parentId: nil, searchTerm: query.isEmpty ? nil : query, startIndex: shown.count),
            // A search meanwhile put other titles there.
            items == shown else { return }
        let known = Set(shown.map(\.id))
        items += next.filter { !known.contains($0.id) }
        hasMore = next.count == JellyfinService.pageSize
    }

    private func loadInitial() async {
        isLoading = true; error = nil
        do {
            async let all = JellyfinService.shared.items(parentId: nil, searchTerm: nil)
            watching = (try? await JellyfinService.shared.continueItems()) ?? []
            items = try await all
            hasMore = items.count == JellyfinService.pageSize
        } catch {
            self.error = String(localized: "library.couldnt_load_your_library")
        }
        isLoading = false
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await runSearch()
        }
    }

    private func runSearch() async {
        isLoading = true; error = nil
        do {
            items = try await JellyfinService.shared.items(
                parentId: nil, searchTerm: query.isEmpty ? nil : query)
            hasMore = items.count == JellyfinService.pageSize
        } catch {
            self.error = String(localized: "library.search_failed")
        }
        isLoading = false
    }
}
