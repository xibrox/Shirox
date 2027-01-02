import Combine
import SwiftUI

/// The Jellyfin library as a page of its own, or the form to connect a server.
struct JellyfinPage: View {
    var body: some View {
        JellyfinEntryView()
            .navigationTitle("Jellyfin")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .fullScreenGrid()
    }
}

/// A show or a film opens its page; an episode plays, and so does a film in a row of what's being
/// watched.
struct JellyfinItemLink<Label: View>: View {
    let item: JellyfinItem
    var playsFilms = false
    @ViewBuilder let label: () -> Label

    static func opensPage(_ item: JellyfinItem, playsFilms: Bool) -> Bool {
        item.type == "Series" || (item.type == "Movie" && !playsFilms)
    }

    var body: some View {
        if Self.opensPage(item, playsFilms: playsFilms) {
            NavigationLink { JellyfinTitlePage(title: item) } label: { label() }
        } else {
            Button { Task { await JellyfinPlaybackCoordinator.shared.play(item: item) } } label: { label() }
        }
    }
}

// MARK: - Home

/// What Home shows of the server: what's being watched there, then what was added last.
@MainActor
final class JellyfinHomeFeed: ObservableObject {
    @Published private(set) var watching: [JellyfinItem] = []
    @Published private(set) var added: [JellyfinItem] = []

    var isEmpty: Bool { watching.isEmpty && added.isEmpty }

    /// A server that doesn't answer, away from home for one, leaves the last answer up.
    func load() async {
        guard JellyfinAuthManager.shared.isAuthenticated else {
            watching = []
            added = []
            return
        }
        async let watching = JellyfinService.shared.continueItems()
        async let added = JellyfinService.shared.recentlyAdded()
        if let items = try? await watching { self.watching = items }
        if let items = try? await added { self.added = items }
        // The sign-in ran out while asking.
        if !JellyfinAuthManager.shared.isAuthenticated {
            self.watching = []
            self.added = []
        }
    }
}

/// Jellyfin's row on Home, where it's a list of rows.
struct JellyfinHomeRow: View {
    @ObservedObject var feed: JellyfinHomeFeed

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HomeRowHeader(title: "Jellyfin") {
                NavigationLink { JellyfinPage() } label: { SeeAllLabel() }
                    .pressable()
            }
            if feed.watching.isEmpty {
                HomeShelf(items: feed.added) { item in
                    JellyfinItemLink(item: item) { JellyfinPosterCard(item: item) }
                        .pressable()
                        .frame(width: 155)
                }
            } else {
                HomeShelf(items: feed.watching) { item in
                    JellyfinItemLink(item: item, playsFilms: true) { JellyfinContinueCard(item: item) }
                        .pressable()
                        .frame(width: 240)
                }
            }
        }
    }
}

// MARK: - Matches for a title

/// The server's own copies of a title, for Search and the source picker.
@MainActor
final class JellyfinMatches: ObservableObject {
    @Published private(set) var items: [JellyfinItem] = []

    func search(_ title: String) async {
        items = []
        let title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, JellyfinAuthManager.shared.isAuthenticated else { return }
        for term in Self.searchTerms(for: title) {
            // The server not answering isn't worth an error beside the results that did come.
            guard let found = try? await JellyfinService.shared.items(parentId: nil, searchTerm: term),
                  !Task.isCancelled else { return }
            guard !found.isEmpty else { continue }
            items = Array(SearchResultMatcher.ranked(query: title, items: found, title: { $0.name }).prefix(12))
            return
        }
    }

    /// What to ask the server for, in turn: it keeps a show's seasons under one name, where AniList
    /// has "… Season 2" and "…: Subtitle" as titles of their own.
    nonisolated static func searchTerms(for title: String) -> [String] {
        let season = #"[\s:\-]*\b(season \d+|\d+(st|nd|rd|th) season|part \d+|cour \d+)\b"#
        let whole = title.replacingOccurrences(of: season, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        let beforeColon = whole.components(separatedBy: ": ").first ?? whole
        var seen = Set<String>()
        return [title, whole, beforeColon].filter { $0.count > 1 && seen.insert($0).inserted }
    }
}

/// Those copies as a row of posters.
struct JellyfinMatchesShelf: View {
    let items: [JellyfinItem]
    var margin: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Not a Label, which a list tints and spaces its own way.
            HStack(spacing: 8) {
                IconView("server.rack")
                Text("jellyfin.on_your_server")
            }
            .font(.headline)
                .padding(.horizontal, margin)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(items) { item in
                        JellyfinItemLink(item: item) { JellyfinPosterCard(item: item) }
                            .pressable()
                            .frame(width: 104)
                    }
                }
                .padding(.horizontal, margin)
            }
        }
        .padding(.vertical, 10)
    }
}
