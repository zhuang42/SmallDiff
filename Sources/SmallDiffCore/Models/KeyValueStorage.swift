import Foundation

public enum SmallDiffStorageKeys {
    public static let activeServiceConfig = "smalldiff.activeServiceConfig.v1"
    public static let consentedExternalOrigins = "smalldiff.consentedExternalOrigins.v1"
    public static let apiKeyAccount = "smalldiff.activeApiKey.v1"
    public static let voiceServiceConfig = "smalldiff.voiceServiceConfig.v1"
    public static let consentedVoiceOrigins = "smalldiff.consentedVoiceOrigins.v1"
    public static let voiceAPIKeyAccount = "smalldiff.voiceApiKey.v1"
    public static let adaptiveVocabulary = "smalldiff.adaptiveVocabulary.v1"
    public static let sharedAppGroupID = "group.com.smalldiff.shared"
    public static let sharedKeychainService = "com.smalldiff.shared.credentials"
}

public protocol ConfigStorage: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

public protocol SecretStore: Sendable {
    func readSecret(forAccount account: String) throws -> String?
    func saveSecret(_ secret: String, forAccount account: String) throws
    func deleteSecret(forAccount account: String) throws
}

public final class InMemoryConfigStorage: ConfigStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func set(_ data: Data?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let data {
            values[key] = data
        } else {
            values.removeValue(forKey: key)
        }
    }
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]

    public init() {}

    public func readSecret(forAccount account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return secrets[account]
    }

    public func saveSecret(_ secret: String, forAccount account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets[account] = secret
    }

    public func deleteSecret(forAccount account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets.removeValue(forKey: account)
    }
}
