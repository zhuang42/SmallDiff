import Foundation

/// Persists SayKey cloud/on-device voice configuration, personal lexicon, Keychain voice API key,
/// and per-origin external audio upload consent across app + keyboard extension via shared App Group storage.
public final class VoiceConfigManager: @unchecked Sendable {
    private let storage: ConfigStorage
    private let secretStore: SecretStore
    private let defaultConfig: VoiceServiceConfig
    private let client: VoiceTranscriptionClient
    private let lock = NSLock()
    public let adaptiveVocabulary: AdaptiveVocabularyStore

    private var cachedConfig: VoiceServiceConfig
    private var cachedConsentedOrigins: Set<String>
    public var onConfigChanged: ((VoiceServiceConfig) -> Void)?

    public init(
        storage: ConfigStorage,
        secretStore: SecretStore,
        defaultConfig: VoiceServiceConfig = .iOSDefault,
        client: VoiceTranscriptionClient = CloudVoiceClient()
    ) {
        self.storage = storage
        self.secretStore = secretStore
        self.defaultConfig = defaultConfig
        self.client = client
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

    /// Resolves the effective API key: prefers the dedicated voice key, or reuses the shared
    /// Refine API key when `reuseRefineAPIKey` is enabled and the Refine endpoint matches the voice provider
    /// (so a single `GEMINI_API_KEY` seamlessly powers both Gemini Live Voice and Gemini 3.8 Flash Refine!).
    public func effectiveAPIKey(fallbackRefineKey: String? = nil) -> String? {
        let config = activeConfig
        if let dedicated = readDedicatedVoiceAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !dedicated.isEmpty {
            let dedicatedMismatch =
                (config.engine.isGoogleGemini && dedicated.hasPrefix("sk-")) ||
                (!config.engine.isGoogleGemini && dedicated.hasPrefix("AIza"))
            if !dedicatedMismatch {
                return dedicated
            }
        }
        return resolvedSharedRefineKey(for: config, fallbackRefineKey: fallbackRefineKey)
    }

    /// Checks whether a candidate Refine API key is provider-compatible with `voiceConfig`.
    private func resolvedSharedRefineKey(
        for voiceConfig: VoiceServiceConfig,
        fallbackRefineKey: String?
    ) -> String? {
        guard voiceConfig.reuseRefineAPIKey, voiceConfig.engine.requiresNetwork else {
            return nil
        }
        let candidate: String?
        if let fallback = fallbackRefineKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty {
            candidate = fallback
        } else if let storedRefine = try? secretStore.readSecret(forAccount: SmallDiffStorageKeys.apiKeyAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !storedRefine.isEmpty {
            candidate = storedRefine
        } else {
            candidate = nil
        }

        guard let key = candidate, !key.isEmpty else { return nil }

        let savedRefineConfig = Self.loadRefineConfig(from: storage)
        if voiceConfig.engine.isGoogleGemini {
            if let refine = savedRefineConfig {
                return refine.isGoogleGeminiEndpoint ? key : nil
            }
            // No saved refine config yet: accept Google AI Studio keys (`AIza...`), never leak OpenAI `sk-` keys.
            return key.hasPrefix("sk-") ? nil : key
        } else {
            if let refine = savedRefineConfig, refine.isGoogleGeminiEndpoint {
                return nil
            }
            return key.hasPrefix("AIza") ? nil : key
        }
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
        fallbackRefineKey: String? = nil
    ) async -> Result<ConnectionTestResult, VoiceError> {
        let trimmedDraftKey = draftAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedKey: String?
        if !trimmedDraftKey.isEmpty {
            resolvedKey = trimmedDraftKey
        } else {
            resolvedKey = resolvedSharedRefineKey(for: draftConfig, fallbackRefineKey: fallbackRefineKey)
        }

        do {
            let result = try await client.testVoiceConnection(config: draftConfig, apiKey: resolvedKey)
            try save(config: draftConfig, dedicatedAPIKey: trimmedDraftKey, updateAPIKey: true)
            return .success(result)
        } catch let error as VoiceError {
            return .failure(error)
        } catch {
            return .failure(.networkUnavailable(error.localizedDescription))
        }
    }

    // MARK: - Adaptive Vocabulary Helpers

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
    /// and engine budget (`1_000` for Google Gemini Live 1, `100` for Apple Speech).
    public func resolvedVocabulary(
        for context: VocabularyContext = VocabularyContext(),
        limit: Int? = nil,
        now: Date = Date()
    ) -> [String] {
        let config = activeConfig
        let effectiveLimit = limit ?? (config.engine.isGoogleGemini ? 1_000 : 100)
        guard effectiveLimit > 0 else { return [] }

        var merged: [String] = []
        var seen = Set<String>()

        func appendIfNew(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, merged.count < effectiveLimit else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                merged.append(trimmed)
            }
        }

        if config.adaptiveVocabularyEnabled {
            for term in adaptiveVocabulary.rankTerms(for: context, limit: effectiveLimit, now: now) {
                appendIfNew(term)
            }
        }

        // Preserve backwards compatibility for any legacy manually-added lexicon entries.
        for entry in config.lexicon where entry.allowCloud {
            appendIfNew(entry.canonical)
        }

        return merged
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
        var updated = activeConfig
        if !updated.lexicon.isEmpty {
            updated.lexicon = []
            try? save(config: updated)
        }
    }

    // MARK: - Legacy Personal Lexicon Helpers

    public func addLexiconTerm(_ canonical: String, aliases: [String] = [], allowCloud: Bool = true) {
        let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = activeConfig
        if let idx = updated.lexicon.firstIndex(where: { $0.canonical.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            updated.lexicon[idx].canonical = trimmed
            updated.lexicon[idx].allowCloud = allowCloud
            if !aliases.isEmpty {
                updated.lexicon[idx].aliases = aliases
            }
        } else {
            updated.lexicon.insert(
                VoiceLexiconEntry(canonical: trimmed, aliases: aliases, allowCloud: allowCloud),
                at: 0
            )
        }
        try? save(config: updated)
    }

    public func removeLexiconTerm(id: UUID) {
        var updated = activeConfig
        updated.lexicon.removeAll { $0.id == id }
        try? save(config: updated)
    }

    public func toggleLexiconCloud(id: UUID) {
        var updated = activeConfig
        guard let idx = updated.lexicon.firstIndex(where: { $0.id == id }) else { return }
        updated.lexicon[idx].allowCloud.toggle()
        try? save(config: updated)
    }

    public func installStarterLexiconIfEmpty() {
        var updated = activeConfig
        guard updated.lexicon.isEmpty else { return }
        updated.lexicon = VoiceLexiconEntry.starterSamples
        try? save(config: updated)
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
