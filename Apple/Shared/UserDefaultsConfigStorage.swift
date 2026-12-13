import Foundation
import SmallDiffCore

/// Stores ONLY non-secret service settings and external-endpoint consent flags.
/// SmallDiff never persists user text or refined drafts.
public final class UserDefaultsConfigStorage: ConfigStorage, @unchecked Sendable {
    private let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            return shared
        }
        return .standard
    }

    public func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    public func set(_ data: Data?, forKey key: String) {
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
