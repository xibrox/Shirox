import SwiftUI

/// What a module is for. Shirox's own come with the app: videos on the device and Jellyfin.
enum ModuleKind: String, CaseIterable, Identifiable {
    case anime, manga, novel, shirox

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anime: return String(localized: "common.anime")
        case .manga: return String(localized: "common.manga")
        case .novel: return String(localized: "common.novels")
        case .shirox: return "Shirox"
        }
    }
}

extension ModuleDefinition {
    var kind: ModuleKind {
        if isLocalPlayback || isJellyfin { return .shirox }
        if isNovel { return .novel }
        return isManga ? .manga : .anime
    }
}

/// One heading of the Modules page and what's under it. No kind: the pinned ones.
struct ModuleGroup: Identifiable, Equatable {
    let kind: ModuleKind?
    let modules: [ModuleDefinition]

    var id: String { kind?.rawValue ?? "pinned" }
}

enum ModuleGrouping {
    /// The pinned modules, Shirox's own, then anime, manga and novels, each in the list's order and in one
    /// group only. Groups with nothing in them are left out.
    static func groups(_ modules: [ModuleDefinition], pinned: Set<String>,
                       kind: ModuleKind? = nil, query: String = "") -> [ModuleGroup] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let shown = modules.filter {
            (kind == nil || $0.kind == kind) && (query.isEmpty || $0.sourceName.localizedCaseInsensitiveContains(query))
        }
        let rest = shown.filter { !pinned.contains($0.id) }
        return ([ModuleGroup(kind: nil, modules: shown.filter { pinned.contains($0.id) })]
            + [ModuleKind.shirox, .anime, .manga, .novel].map { kind in ModuleGroup(kind: kind, modules: rest.filter { $0.kind == kind }) })
            .filter { !$0.modules.isEmpty }
    }

    /// `modules` after a drag inside one group: its members swap places among themselves and every
    /// other module stays where it is.
    static func moving(_ modules: [ModuleDefinition], in group: [ModuleDefinition],
                       from source: IndexSet, to destination: Int) -> [ModuleDefinition] {
        let ids = Set(group.map(\.id))
        var moved = group
        moved.move(fromOffsets: source, toOffset: destination)
        var next = moved.makeIterator()
        return modules.map { ids.contains($0.id) ? next.next() ?? $0 : $0 }
    }

    /// The modules an episode can be searched in, the pinned ones first.
    static func episodeSources(_ modules: [ModuleDefinition], pinned: Set<String>) -> [ModuleDefinition] {
        let anime = modules.filter { $0.kind == .anime }
        return anime.filter { pinned.contains($0.id) } + anime.filter { !pinned.contains($0.id) }
    }
}
