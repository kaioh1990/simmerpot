import Foundation

/// Saves and loads the last confirmed `CookerStatus` in the App Group shared by
/// the app and its widget. If the group is unavailable (for example an unsigned
/// build without the entitlement), every call quietly does nothing: no crash,
/// and the app is unaffected.
struct StatusStore {
    static let appGroupIdentifier = "group.com.kaioh.simmerpot"
    static let statusKey = "SimmerpotCookerStatus"

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = StatusStore.makeDefaults()) {
        self.defaults = defaults
    }

    func load() -> CookerStatus? {
        guard let defaults, let data = defaults.data(forKey: Self.statusKey) else { return nil }
        return try? JSONDecoder().decode(CookerStatus.self, from: data)
    }

    func save(_ status: CookerStatus) {
        guard let defaults, let data = try? JSONEncoder().encode(status) else { return }
        defaults.set(data, forKey: Self.statusKey)
    }

    func clear() {
        defaults?.removeObject(forKey: Self.statusKey)
    }

    /// Returns the shared suite only when the App Group container actually
    /// exists; otherwise nil, so the store is a silent no-op.
    private static func makeDefaults() -> UserDefaults? {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) != nil else {
            return nil
        }
        return UserDefaults(suiteName: appGroupIdentifier)
    }
}
