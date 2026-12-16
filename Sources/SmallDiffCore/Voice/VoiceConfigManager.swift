import Foundation

/// Persists SayKey voice configuration, Keychain voice API key, Adaptive Vocabulary,
/// and per-origin external audio upload consent across app + keyboard extension via shared App Group storage.
public final class VoiceConfigManager: @unchecked Sendable {
    private let storage: ConfigStorage
    private let secretStore: SecretStore
    private let defaultConfig: VoiceServiceConfig
    private let connectionTester: any VoiceConnectionTester
    private let lock = NSLock()
    public let adaptiveVocabulary: AdaptiveVocabularyStore

    private var cachedConfig: VoiceServiceConfig
    private var cachedConsentedOrigins: Set<String>
    public var onConfigChanged: ((VoiceServiceConfig) -> Void)?

    public init(
        storage: ConfigStorage,
        secretStore: SecretStore,
        defaultConfig: VoiceServiceConfig = .iOSDefault,
        connectionTester: any VoiceConnectionTester = GeminiVoiceConnectionTester()
    ) {
        self.storage = storage
        self.secretStore = secretStore
        self.defaultConfig = defaultConfig
        self.connectionTester = connectionTester
        self.adaptiveVocabulary = AdaptiveVocabularyStore(storage: storage)
        self.cachedConfig = Self.loadConfig(from: storage) ?? defaultConfig
        self.cachedConsentedOrigins = Self.loadConsentedOrigins(from: storage)
    }

    public var activeConfig: VoiceServiceConfig {
        lock.lock()
        defer { lock.unlock() }
        return cachedConfig
    }

    public func reloadFromStorage() {
        let loadedConfig = Self.loadConfig(from: storage) ?? defaultConfig
        let loadedOrigins = Self.loadConsentedOrigins(from: storage)
        adaptiveVocabulary.reloadFromStorage()
        lock.lock()
        cachedConfig = loadedConfig
        cachedConsentedOrigins = loadedOrigins
        lock.unlock()
    }

    public func readDedicatedVoiceAPIKey() -> String? {
        try? secretStore.readSecret(forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)
    }

    /// Resolves the effective Gemini API key: prefers the dedicated voice key, or shares the
    /// Refine Gemini API key when `reuseRefineAPIKey` is enabled.
    public func effectiveAPIKey(sharedRefineKey: String? = nil) -> String? {
        let config = activeConfig
        guard config.engine.requiresNetwork else { return nil }
        if let dedicated = readDedicatedVoiceAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !dedicated.isEmpty {
            return dedicated
        }
        return resolvedSharedGeminiKey(for: config, sharedRefineKey: sharedRefineKey)
    }

    private func resolvedSharedGeminiKey(
        for voiceConfig: VoiceServiceConfig,
        sharedRefineKey: String?
    ) -> String? {
        guard voiceConfig.reuseRefineAPIKey, voiceConfig.engine.requiresNetwork else {
            return nil
        }
        let candidate: String?
        if let provided = sharedRefineKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !provided.isEmpty {
            candidate = provided
        } else if let stored = try? secretStore.readSecret(forAccount: SmallDiffStorageKeys.apiKeyAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !stored.isEmpty {
            candidate = stored
        } else {
            candidate = nil
        }

        guard let key = candidate, !key.isEmpty else { return nil }

        if let refine = Self.loadRefineConfig(from: storage) {
            return refine.isGoogleGeminiEndpoint ? key : nil
        }
        // No saved refine config yet: never leak an OpenAI `sk-` key to Google Gemini.
        return key.hasPrefix("sk-") ? nil : key
    }

    public func requiresConsent(for config: VoiceServiceConfig? = nil) -> Bool {
        let target = config ?? activeConfig
        guard target.engine.requiresNetwork,
              let url = target.normalizedBaseURL,
              EndpointTrust.requiresExternalConsent(for: url),
              let origin = target.originKey else {
            return false
        }
        return !hasConsented(toOrigin: origin)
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
            storage.set(data, forKey: SmallDiffStorageKeys.consentedVoiceOrigins)
        }
    }

    public func resetConsents() {
        lock.lock()
        cachedConsentedOrigins.removeAll()
        lock.unlock()
        storage.set(nil, forKey: SmallDiffStorageKeys.consentedVoiceOrigins)
    }

    /// Saves updated voice config (and optional dedicated API key) immediately.
    public func save(config: VoiceServiceConfig, dedicatedAPIKey: String? = nil, updateAPIKey: Bool = false) throws {
        let encoded = try JSONEncoder().encode(config)
        if updateAPIKey {
            let trimmed = dedicatedAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                try secretStore.saveSecret(trimmed, forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)
            } else {
                try secretStore.deleteSecret(forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)
            }
        }
        storage.set(encoded, forKey: SmallDiffStorageKeys.voiceServiceConfig)

        lock.lock()
        cachedConfig = config
        let callback = onConfigChanged
        lock.unlock()
        callback?(config)
    }

    /// Tests a draft voice configuration BEFORE switching active config.
    public func testAndApply(
        draftConfig: VoiceServiceConfig,
        draftAPIKey: String?,
        sharedRefineKey: String? = nil
    ) async -> Result<ConnectionTestResult, VoiceError> {
        let trimmedDraftKey = draftAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedKey: String? = !trimmedDraftKey.isEmpty
            ? trimmedDraftKey
            : resolvedSharedGeminiKey(for: draftConfig, sharedRefineKey: sharedRefineKey)

        do {
            let result = try await connectionTester.testVoiceConnection(config: draftConfig, apiKey: resolvedKey)
            try save(config: draftConfig, dedicatedAPIKey: trimmedDraftKey, updateAPIKey: true)
            return .success(result)
        } catch let error as VoiceError {
            return .failure(error)
        } catch {
            return .failure(.networkUnavailable(error.localizedDescription))
        }
    }

    // MARK: - Adaptive Vocabulary

    /// Records sanitized short terms harvested from the active window or a user's post-dictation correction.
    /// No-op when `adaptiveVocabularyEnabled` is turned off.
    @discardableResult
    public func recordAdaptiveTerms(
        _ terms: [String],
        source: AdaptiveVocabSource,
        appBundleID: String? = nil,
        topicKeys: [String] = [],
        now: Date = Date()
    ) -> Int {
        guard activeConfig.adaptiveVocabularyEnabled else { return 0 }
        return adaptiveVocabulary.record(
            terms: terms,
            source: source,
            appBundleID: appBundleID,
            topicKeys: topicKeys,
            now: now
        )
    }

    /// Resolves the final ranked vocabulary list tailored to the current conversation context
    /// and engine physics (empirically validated via native Swift real-audio evals):
    /// - Google Gemini Live 1: `limit: 1_000`, full ACT-R + PMI ranking (`R@1000 = 75.29%`).
    /// - Apple On-Device (`SpeechAnalyzer` `DictationTranscriber`): `limit: 10`, unpadded
    ///   `requireContextualSignal: true` (real-audio dilution sweep proved `K=30..100` loses
    ///   `-25 pts` entity recall and adds `+250–400 ms` FST latency vs `K<=10`).
    public func resolvedVocabulary(
        for context: VocabularyContext = VocabularyContext(),
        limit: Int? = nil,
        now: Date = Date()
    ) -> [String] {
        let config = activeConfig
        let isAppleOnDevice = (config.engine == .appleOnDevice)
        let effectiveLimit = limit ?? (isAppleOnDevice ? 10 : 1_000)
        guard effectiveLimit > 0, config.adaptiveVocabularyEnabled else { return [] }

        return adaptiveVocabulary.rankTerms(
            for: context,
            limit: effectiveLimit,
            requireContextualSignal: isAppleOnDevice,
            now: now
        )
    }

    public func setAdaptiveVocabularyEnabled(_ enabled: Bool) {
        var updated = activeConfig
        guard updated.adaptiveVocabularyEnabled != enabled else { return }
        updated.adaptiveVocabularyEnabled = enabled
        try? save(config: updated)
    }

    public func removeAdaptiveTerm(_ term: String) {
        adaptiveVocabulary.remove(term: term)
    }

    public func clearAdaptiveVocabulary() {
        adaptiveVocabulary.clear()
    }

    private static func loadConfig(from storage: ConfigStorage) -> VoiceServiceConfig? {
        guard let data = storage.data(forKey: SmallDiffStorageKeys.voiceServiceConfig) else {
            return nil
        }
        return try? JSONDecoder().decode(VoiceServiceConfig.self, from: data)
    }

    private static func loadRefineConfig(from storage: ConfigStorage) -> ServiceConfig? {
        guard let data = storage.data(forKey: SmallDiffStorageKeys.activeServiceConfig) else {
            return nil
        }
        return try? JSONDecoder().decode(ServiceConfig.self, from: data)
    }

    private static func loadConsentedOrigins(from storage: ConfigStorage) -> Set<String> {
        guard let data = storage.data(forKey: SmallDiffStorageKeys.consentedVoiceOrigins),
              let array = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(array)
    }
}
