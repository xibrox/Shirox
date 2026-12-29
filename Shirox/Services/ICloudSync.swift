import Combine
import Foundation

/// Where the synced data is kept: iCloud's key-value store, or a dictionary in tests.
protocol SyncStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: SyncStore {}

/// Keeps settings, modules, My Library and progress the same on a person's devices, through iCloud.
///
/// The parts are the backup's, each under its own key, and every device merges what the others
/// sent into its own data (see `SyncMerge`). Sign-ins stay on their device: a refresh token works
/// for one of them only.
///
/// iCloud needs an entitlement only a signed copy can have (TestFlight), so a sideloaded one says
/// it isn't available. shortcut: the key-value store holds 1 MB; move to iCloud files when
/// someone's library no longer fits.
@MainActor
final class ICloudSync: ObservableObject {
    static let shared = ICloudSync(store: NSUbiquitousKeyValueStore.default,
                                   sections: BackupManager.defaultSections.filter { $0.id != BackupSectionID.accounts },
                                   stateURL: { AppDirectories.applicationSupport.appendingPathComponent("icloud-sync.json") })

    enum Status: Equatable {
        case idle, unavailable, tooLarge
        case synced(Date)
    }

    /// The profile that syncs. One a device: two people's data would be mixed otherwise.
    nonisolated static let profileKey = "iCloudSyncProfile"
    static let limit = 1_000_000

    @Published private(set) var status = Status.idle
    @Published private(set) var isSyncing = false

    private let store: SyncStore
    private let sections: [AnyBackupSection]
    /// Read each time: the file is the profile's, and is swapped with the rest of it.
    private let stateURL: () -> URL
    /// Data isn't replaced under a playing video.
    var mayApply: () -> Bool = {
        #if os(iOS)
        !PlayerPresenter.shared.isPlayerPresented
        #else
        true
        #endif
    }
    private var needsAnother = false
    private var observer: NSObjectProtocol?
    private var libraryChanges: AnyCancellable?

    init(store: SyncStore, sections: [AnyBackupSection], stateURL: @escaping () -> URL) {
        self.store = store
        self.sections = sections
        self.stateURL = stateURL
    }

    var isOn: Bool {
        guard let id = UserDefaults.standard.string(forKey: Self.profileKey) else { return false }
        return id == ProfileManager.shared.active?.id.uuidString
    }

    func setOn(_ on: Bool) {
        objectWillChange.send()
        if on, let id = ProfileManager.shared.active?.id.uuidString {
            UserDefaults.standard.set(id, forKey: Self.profileKey)
            Task { await syncIfOn() }
        } else {
            UserDefaults.standard.removeObject(forKey: Self.profileKey)
            // Turned on again later, everything is combined rather than compared with today.
            try? FileManager.default.removeItem(at: stateURL())
            status = .idle
        }
    }

    /// At launch, coming back, leaving, after a change in My Library, and when another device sent
    /// something.
    func syncIfOn() async {
        guard isOn else { return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main
            ) { [weak self] note in
                let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                Task { @MainActor in
                    if reason == NSUbiquitousKeyValueStoreQuotaViolationChange { self?.status = .tooLarge }
                    await self?.syncIfOn()
                }
            }
            libraryChanges = LocalLibraryManager.shared.$entries.dropFirst()
                .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in Task { @MainActor in await self?.syncIfOn() } }
        }
        guard !isSyncing else {
            needsAnother = true
            return
        }
        repeat {
            needsAnother = false
            await sync()
        } while needsAnother && isOn
    }

    func sync() async {
        guard store.synchronize() else {
            status = .unavailable
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let url = stateURL()
        var states = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode([String: SyncState].self, from: $0) } ?? [:]
        var fits = true
        for section in sections {
            var state = states[section.id] ?? SyncState()
            if await !sync(section, &state) { fits = false }
            states[section.id] = state
            // The profile was switched while a module was fetched: what follows isn't its data.
            guard stateURL() == url else { return }
        }
        try? JSONEncoder().encode(states).write(to: url, options: .atomic)
        store.synchronize()
        status = fits ? .synced(Date()) : .tooLarge
    }

    /// False when the data doesn't fit in iCloud.
    private func sync(_ section: AnyBackupSection, _ state: inout SyncState) async -> Bool {
        let key = Self.key(section.id)
        let stored = store.data(forKey: key)
        let remote = stored.flatMap(Self.unpack)
        // Written by a newer version, or damaged: leave it.
        if stored != nil, remote == nil { return true }
        guard let local = export(section) else { return true }
        // Two versions of the app that keep progress differently can't read each other's.
        if let remote, Self.version(remote.payload) != Self.version(local) { return true }

        guard let remote else {
            guard let data = Self.pack(state.upload(local, over: nil)), fits(data, key) else { return false }
            store.set(data, forKey: key)
            state.base = local
            return true
        }

        let ancestor = state.ancestor(of: remote)
        let merged = Self.canonical(SyncMerge.merge(base: ancestor, local: local, remote: remote.payload) ?? local, section)
        if merged != remote.payload {
            guard let data = Self.pack(state.upload(merged, over: remote)), fits(data, key) else { return false }
            store.set(data, forKey: key)
        } else {
            state.seen.merge(remote.seen, uniquingKeysWith: max)
        }
        if merged == local {
            state.base = merged
        } else {
            // The base stays: next time the same merge is made, and applied.
            guard mayApply() else { return true }
            guard (try? await section.apply(merged)) != nil else { return true }
            // What this device has now, not what it was sent: a font it lacks isn't "changed here".
            let after = export(section) ?? merged
            state.base = section.id == BackupSectionID.modules
                ? Self.settledModules(after: after, merged: merged, ancestor: ancestor) : after
        }
        state.received = remote.payload
        return true
    }

    private func export(_ section: AnyBackupSection) -> JSONValue? {
        guard let value = try? section.export() else { return nil }
        return Self.canonical(value, section)
    }

    private static func canonical(_ value: JSONValue, _ section: AnyBackupSection) -> JSONValue {
        var value = SyncMerge.canonical(value, sortsStrings: section.id == BackupSectionID.progress)
        // Which module is in use is each device's own.
        if section.id == BackupSectionID.modules, case .object(var object) = value {
            object["activeModuleId"] = nil
            object["lastUsedModuleId"] = nil
            value = .object(object)
        }
        return value
    }

    /// Modules are fetched from their sites, which can fail. One that wasn't installed isn't noted
    /// as agreed on, or it would look removed here next time and vanish everywhere.
    static func settledModules(after: JSONValue, merged: JSONValue, ancestor: JSONValue?) -> JSONValue {
        func modules(_ value: JSONValue?) -> [JSONValue] {
            if case .object(let object)? = value, case .array(let items)? = object["modules"] { return items }
            return []
        }
        guard case .object(var object) = after else { return after }
        let known = Set((modules(merged) + modules(ancestor)).compactMap(SyncMerge.identity))
        object["modules"] = .array(modules(after).filter { SyncMerge.identity($0).map(known.contains) ?? false })
        return .object(object)
    }

    /// 2: what 1 holds has rounded ids.
    private static func key(_ section: String) -> String { "sync2.\(section)" }

    private static func version(_ payload: JSONValue) -> JSONValue? {
        if case .object(let object) = payload { return object["dataVersion"] }
        return nil
    }

    private func fits(_ data: Data, _ key: String) -> Bool {
        let others = sections.map { Self.key($0.id) }.filter { $0 != key }.compactMap { store.data(forKey: $0)?.count }
        return others.reduce(data.count, +) <= Self.limit
    }

    static func pack(_ record: SyncRecord) -> Data? {
        guard let json = try? JSONEncoder().encode(record) else { return nil }
        return try? (json as NSData).compressed(using: .lzfse) as Data
    }

    static func unpack(_ data: Data) -> SyncRecord? {
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONDecoder().decode(SyncRecord.self, from: json)
    }
}
