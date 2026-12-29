import Combine
import SwiftUI

final class EpisodeSortManager: ObservableObject {
    nonisolated(unsafe) static let shared = EpisodeSortManager()
    
    @AppStorage("defaultReverseSort") var defaultReverseSort = false
    
    private let preferencesKey = "individualSortPreferences"
    
    private init() {}
    
    /// The order picked for `id`; with none, `unset`, or the episode list's setting.
    func isReversed(for id: String, unset: Bool? = nil) -> Bool {
        let prefs = UserDefaults.standard.dictionary(forKey: preferencesKey) as? [String: Bool] ?? [:]
        return prefs[id] ?? unset ?? defaultReverseSort
    }
    
    func setReversed(_ reversed: Bool, for id: String) {
        var prefs = UserDefaults.standard.dictionary(forKey: preferencesKey) as? [String: Bool] ?? [:]
        prefs[id] = reversed
        UserDefaults.standard.set(prefs, forKey: preferencesKey)
    }
    
    func clearAllIndividualPreferences() {
        UserDefaults.standard.removeObject(forKey: preferencesKey)
    }
}
