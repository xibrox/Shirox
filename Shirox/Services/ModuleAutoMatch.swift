import Foundation

/// Finding an episode without the module picker: the modules chosen in Settings are tried one after
/// another, and the first with the episode plays it.
enum ModuleAutoMatch {
    static let enabledKey = "autoMatchModules"
    static let orderKey = "autoMatchModuleOrder"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static var order: [String] {
        get { UserDefaults.standard.stringArray(forKey: orderKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: orderKey) }
    }

    /// The modules to try, in order; none when it's off. One that was removed is passed over.
    static func modules(from installed: [ModuleDefinition], enabled: Bool = isEnabled, order: [String] = order) -> [ModuleDefinition] {
        guard enabled else { return [] }
        return order.compactMap { id in installed.first { $0.id == id } }
    }

    struct Pick<Item> {
        let item: Item
        /// It's the show's first season, where a later one was looked for: right only when its page
        /// lists the later seasons too.
        let needsLaterSeasons: Bool
    }

    /// Words a module adds to a title that don't make it another show.
    private static let notes: Set<String> = ["dub", "sub", "dubbed", "subbed", "uncut", "uncensored", "tv"]

    /// The search result that surely is the show, or nil: nobody looks at it before it plays and is
    /// marked as watched, so a similar name ("Naruto" and "Naruto Shippuden") isn't enough.
    static func pick<Item>(titles: [String], from items: [Item], title: (Item) -> String) -> Pick<Item>? {
        let wanted = titles.map(SearchResultMatcher.parse).filter { !$0.base.isEmpty }
        let found = items.map { item -> (item: Item, parsed: SearchResultMatcher.Parsed) in
            let parsed = SearchResultMatcher.parse(title(item))
            let words = parsed.base.split(separator: " ").filter { !notes.contains(String($0)) }
            return (item, .init(base: words.joined(separator: " "), season: parsed.season))
        }
        if let exact = found.first(where: { wanted.contains($0.parsed) }) {
            return Pick(item: exact.item, needsLaterSeasons: false)
        }
        if let first = found.first(where: { candidate in
            candidate.parsed.season == 1 && wanted.contains { $0.base == candidate.parsed.base }
        }) {
            return Pick(item: first.item, needsLaterSeasons: true)
        }
        return nil
    }
}
