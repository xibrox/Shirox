import Foundation

/// Combines what two devices did to the same data since they last agreed.
///
/// `base` is that agreed state. With it a title missing on one side can be told apart: it was
/// removed there if the base had it, and added on the other side if it didn't.
enum SyncMerge {
    static func merge(base: JSONValue?, local: JSONValue?, remote: JSONValue?) -> JSONValue? {
        if local == remote || remote == base { return local }
        if local == base { return remote }
        // Changed on both sides. A change wins over a removal.
        guard let local, let remote else { return local ?? remote }
        switch (local, remote) {
        case (.object(let l), .object(let r)):
            // A title's progress and status belong together, so the later one is taken whole.
            if let mine = date(l), let theirs = date(r) { return isLater(mine, than: theirs) ? local : remote }
            let b: [String: JSONValue] = if case .object(let object)? = base { object } else { [:] }
            var merged: [String: JSONValue] = [:]
            for key in Set(l.keys).union(r.keys) {
                merged[key] = merge(base: b[key], local: l[key], remote: r[key])
            }
            return .object(merged)
        case (.array(let l), .array(let r)):
            var b: [JSONValue] = []
            if case .array(let items)? = base { b = items }
            guard let mine = keyed(l), let theirs = keyed(r), let old = keyed(b) else { return remote }
            let order = theirs.map(\.id) + mine.map(\.id).filter { !Set(theirs.map(\.id)).contains($0) }
            let localByID = dictionary(mine), remoteByID = dictionary(theirs), baseByID = dictionary(old)
            return .array(order.compactMap { merge(base: baseByID[$0], local: localByID[$0], remote: remoteByID[$0]) })
        default:
            return remote
        }
    }

    /// The same data written the same way: sets come out of the app in any order, and so would
    /// look changed every time.
    static func canonical(_ value: JSONValue, sortsStrings: Bool) -> JSONValue {
        switch value {
        case .object(let object):
            return .object(object.mapValues { canonical($0, sortsStrings: sortsStrings) })
        case .array(let items):
            let items = items.map { canonical($0, sortsStrings: sortsStrings) }
            let strings = items.compactMap { item -> String? in if case .string(let text) = item { text } else { nil } }
            if sortsStrings, strings.count == items.count { return .array(strings.sorted().map(JSONValue.string)) }
            // Newest first, as the app keeps them.
            let dated = items.compactMap { item -> (date: JSONValue, id: String, item: JSONValue)? in
                guard case .object(let object) = item, let date = date(object) else { return nil }
                return (date, identity(item) ?? "", item)
            }
            guard dated.count == items.count else { return .array(items) }
            return .array(dated.sorted {
                $0.date == $1.date ? $0.id < $1.id : isLater($0.date, than: $1.date)
            }.map(\.item))
        default:
            return value
        }
    }

    /// What a list's item is, on any device. Nil for one that can't be told from another.
    static func identity(_ value: JSONValue) -> String? {
        if case .string(let text) = value { return text }
        guard case .object(let object) = value else { return nil }
        func text(_ key: String) -> String? {
            switch object[key] {
            case .string(let text)?: return text
            case .number(let number)?: return "\(number)"
            default: return nil
            }
        }
        if case .object(let media)? = object["media"], let provider = media["provider"], let id = media["id"] {
            return "\(provider) \(id) \(media["type"].map { "\($0)" } ?? "")"
        }
        // A card in Continue Watching: its own id is made up on each device, the show isn't.
        if object["lastWatchedAt"] != nil {
            if let id = text("aniListID") { return "anilist \(id)" }
            if let id = text("malID") { return "mal \(id)" }
            return "\(text("moduleId") ?? "") \(text("mediaTitle") ?? "")"
        }
        return text("scriptUrl") ?? text("mangaHref") ?? text("mediaId") ?? text("id")
    }

    /// Each item with its identity; a second one with the same gets a number, so neither is lost.
    private static func keyed(_ items: [JSONValue]) -> [(id: String, item: JSONValue)]? {
        var counts: [String: Int] = [:]
        var result: [(id: String, item: JSONValue)] = []
        for item in items {
            guard let id = identity(item) else { return nil }
            counts[id, default: 0] += 1
            result.append((counts[id] == 1 ? id : "\(id) #\(counts[id] ?? 0)", item))
        }
        return result
    }

    private static func dictionary(_ items: [(id: String, item: JSONValue)]) -> [String: JSONValue] {
        Dictionary(items.map { ($0.id, $0.item) }, uniquingKeysWith: { first, _ in first })
    }

    private static func date(_ object: [String: JSONValue]) -> JSONValue? {
        for key in ["lastWatchedAt", "lastReadAt", "watchedAt", "updatedAt"] {
            if let date = object[key], date != .null { return date }
        }
        return nil
    }

    private static func isLater(_ date: JSONValue, than other: JSONValue) -> Bool {
        switch (date, other) {
        case (.number(let a), .number(let b)): return a > b
        // ISO 8601 in UTC sorts as text.
        case (.string(let a), .string(let b)): return a > b
        default: return false
        }
    }
}

/// One part of the data (settings, modules, progress…) as it travels between devices.
struct SyncRecord: Codable, Equatable {
    var payload: JSONValue
    /// How many of each device's uploads this one already contains.
    var seen: [String: Int]
}

/// What one device remembers about a part between syncs.
struct SyncState: Codable {
    var device = UUID().uuidString
    var uploads = 0
    var seen: [String: Int] = [:]
    /// What this device and the cloud last agreed on.
    var base: JSONValue?
    /// What another device last sent. Two devices that upload at the same moment leave only one
    /// upload in iCloud; when that isn't ours, this is the last state both knew.
    var received: JSONValue?

    /// The state to compare with, for what's now in the cloud.
    func ancestor(of remote: SyncRecord) -> JSONValue? {
        // No sign of this device: another iCloud account, or a device that never saw ours.
        guard let known = remote.seen[device] else { return uploads == 0 ? base : nil }
        return known >= uploads ? base : received
    }

    /// The record to upload with `payload`, given what's in the cloud.
    mutating func upload(_ payload: JSONValue, over remote: SyncRecord?) -> SyncRecord {
        uploads += 1
        seen.merge(remote?.seen ?? [:], uniquingKeysWith: max)
        seen[device] = uploads
        return SyncRecord(payload: payload, seen: seen)
    }
}
