import Foundation

/// Manages active service configuration, external host consent, and Keychain-backed API keys.
/// Enforces the PRD invariant: when a connection test fails, the currently active service is NOT switched.
public final class ServiceConfigManager: @unchecked Sendable {
    private let storage: ConfigStorage
    private let secretStore: SecretStore
    private let defaultConfig: ServiceConfig
    private let client: RefineServiceClient
    private let lock = NSLock()

    private var cachedConfig: ServiceConfig
    private var cachedConsentedOrigins: Set<String>
    public var onConfigChanged: ((ServiceConfig) -> Void)?

    public init(
        storage: ConfigStorage,
        secretStore: SecretStore,
        defaultConfig: ServiceConfig,
        client: RefineServiceClient = LLMClient()
    ) {
        self.storage = storage
        self.secretStore = secretStore
        self.defaultConfig = defaultConfig
        self.client = client
        self.cachedConfig = Self.loadConfig(from: storage) ?? defaultConfig
        self.cachedConsentedOrigins = Self.loadConsentedOrigins(from: storage)
    }

    public var hasSavedConfiguration: Bool {
        storage.data(forKey: SmallDiffStorageKeys.activeServiceConfig) != nil
    }

    public var activeConfig: ServiceConfig {
        lock.lock()
        defer { lock.unlock() }
        return cachedConfig
    }

    /// Reloads config from shared storage (useful for iOS keyboard extension reading changes made in the host app).
    public func reloadFromStorage() {
        let loadedConfig = Self.loadConfig(from: storage) ?? defaultConfig
        let loadedOrigins = Self.loadConsentedOrigins(from: storage)
        lock.lock()
        cachedConfig = loadedConfig
        cachedConsentedOrigins = loadedOrigins
        lock.unlock()
    }

    public func readAPIKey() -> String? {
        try? secretStore.readSecret(forAccount: SmallDiffStorageKeys.apiKeyAccount)
    }

    public func hasConsented(toOrigin originKey: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedConsentedOrigins.contains(originKey)
    }

    public func recordConsent(forOrigin originKey: String) {
        lock.lock()
        cachedConsentedOrigins.insert(originKey)
        let snapshot = Array(cachedConsentedOrigins).sorted()
        lock.unlock()

        if let data = try? JSONEncoder().encode(snapshot) {
            storage.set(data, forKey: SmallDiffStorageKeys.consentedExternalOrigins)
        }
    }

    public func resetConsents() {
        lock.lock()
        cachedConsentedOrigins.removeAll()
        lock.unlock()
        storage.set(nil, forKey: SmallDiffStorageKeys.consentedExternalOrigins)
    }

    /// Tests `draftConfig` + `draftAPIKey` BEFORE committing.
    /// If the test fails, `activeConfig` and the saved Keychain API key remain completely unchanged.
    public func testAndApply(
        draftConfig: ServiceConfig,
        draftAPIKey: String?
    ) async -> Result<ConnectionTestResult, RefineError> {
        let normalizedKey = draftAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result = try await client.testConnection(config: draftConfig, apiKey: normalizedKey)
            try persistActive(config: draftConfig, apiKey: normalizedKey)
            return .success(result)
        } catch let error as RefineError {
            return .failure(error)
        } catch {
            return .failure(.networkUnavailable(error.localizedDescription))
        }
    }

    /// Tests a draft configuration without mutating active settings.
    public func testOnly(
        draftConfig: ServiceConfig,
        draftAPIKey: String?
    ) async -> Result<ConnectionTestResult, RefineError> {
        let normalizedKey = draftAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result = try await client.testConnection(config: draftConfig, apiKey: normalizedKey)
            return .success(result)
        } catch let error as RefineError {
            return .failure(error)
        } catch {
            return .failure(.networkUnavailable(error.localizedDescription))
        }
    }

    /// Queries the draft server for available models (Ollama `/api/tags` or OpenAI `/v1/models`).
    public func fetchAvailableModels(
        draftConfig: ServiceConfig,
        draftAPIKey: String?
    ) async -> Result<[DiscoveredModel], RefineError> {
        let normalizedKey = draftAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let models = try await client.listModels(config: draftConfig, apiKey: normalizedKey)
            return .success(models)
        } catch let error as RefineError {
            return .failure(error)
        } catch {
            return .failure(.networkUnavailable(error.localizedDescription))
        }
    }

    /// Persists the preferred refinement style (`minimal` or `native`) immediately without requiring a connection test.
    public func updateDefaultStyle(_ style: RefineStyle) {
        lock.lock()
        var updated = cachedConfig
        let changed = updated.defaultStyle != style
        updated.defaultStyle = style
        cachedConfig = updated
        let callback = onConfigChanged
        lock.unlock()

        guard changed || !hasSavedConfiguration else { return }
        if let encoded = try? JSONEncoder().encode(updated) {
            storage.set(encoded, forKey: SmallDiffStorageKeys.activeServiceConfig)
        }
        callback?(updated)
    }

    /// Persists opt-in macOS Proactive Suggestions preference immediately without requiring a connection test.
    public func updateProactiveEnabled(_ enabled: Bool) {
        lock.lock()
        var updated = cachedConfig
        let changed = updated.proactiveEnabled != enabled
        updated.proactiveEnabled = enabled
        cachedConfig = updated
        let callback = onConfigChanged
        lock.unlock()

        guard changed || !hasSavedConfiguration else { return }
        if let encoded = try? JSONEncoder().encode(updated) {
            storage.set(encoded, forKey: SmallDiffStorageKeys.activeServiceConfig)
        }
        callback?(updated)
    }

    private func persistActive(config: ServiceConfig, apiKey: String?) throws {
        let encoded = try JSONEncoder().encode(config)
        if let apiKey, !apiKey.isEmpty {
            try secretStore.saveSecret(apiKey, forAccount: SmallDiffStorageKeys.apiKeyAccount)
        } else {
            try secretStore.deleteSecret(forAccount: SmallDiffStorageKeys.apiKeyAccount)
        }
        storage.set(encoded, forKey: SmallDiffStorageKeys.activeServiceConfig)

        lock.lock()
        cachedConfig = config
        let callback = onConfigChanged
        lock.unlock()
        callback?(config)
    }

    private static func loadConfig(from storage: ConfigStorage) -> ServiceConfig? {
        guard let data = storage.data(forKey: SmallDiffStorageKeys.activeServiceConfig) else {
            return nil
        }
        return try? JSONDecoder().decode(ServiceConfig.self, from: data)
    }

    private static func loadConsentedOrigins(from storage: ConfigStorage) -> Set<String> {
        guard let data = storage.data(forKey: SmallDiffStorageKeys.consentedExternalOrigins),
              let array = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(array)
    }
}
