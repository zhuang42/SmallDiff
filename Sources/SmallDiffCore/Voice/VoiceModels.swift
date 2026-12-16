import Foundation

/// Speech-to-text engine powering SayKey voice dictation & single-pass voice editing.
public enum VoiceEngineKind: String, Codable, CaseIterable, Identifiable, Sendable, Equatable {
    case geminiLive
    case appleOnDevice

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .geminiLive:
            return "Google Gemini Live 1"
        case .appleOnDevice:
            return "Apple On-Device (Offline)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .geminiLive:
            return "Gemini Live · 实时"
        case .appleOnDevice:
            return "On-Device · 离线"
        }
    }

    public var subtitle: String {
        switch self {
        case .geminiLive:
            return "Real-time WebSocket streaming · 88-lang ZH+EN · single-pass voice edit"
        case .appleOnDevice:
            return "100% offline Apple SpeechAnalyzer · zero API key"
        }
    }

    public var requiresNetwork: Bool {
        self == .geminiLive
    }

    public var supportsLiveStreaming: Bool {
        true
    }

    public var supportsVoiceEditing: Bool {
        self == .geminiLive
    }

    public var supportsSmartMode: Bool {
        self == .geminiLive
    }

    public var keyLabel: String {
        switch self {
        case .geminiLive:
            return "Gemini API Key"
        case .appleOnDevice:
            return "No API Key Required"
        }
    }

    public func defaultConfig(preserving existing: VoiceServiceConfig) -> VoiceServiceConfig {
        switch self {
        case .geminiLive:
            return VoiceServiceConfig(
                engine: .geminiLive,
                baseURLString: "https://generativelanguage.googleapis.com",
                modelName: "gemini-transcribe-live-1",
                transcriptionMode: existing.transcriptionMode,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: true,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
        case .appleOnDevice:
            return VoiceServiceConfig(
                engine: .appleOnDevice,
                baseURLString: "apple://on-device",
                modelName: "Apple Speech (On-Device)",
                transcriptionMode: .verbatim,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: false,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
        }
    }
}

/// Controls whether filler words and inline self-corrections are cleaned up or preserved literally.
public enum VoiceTranscriptionMode: String, Codable, CaseIterable, Identifiable, Sendable, Equatable {
    case smart
    case verbatim

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smart:
            return "Smart"
        case .verbatim:
            return "Verbatim"
        }
    }

    public var shortDescription: String {
        switch self {
        case .smart:
            return "Cleans fillers, self-corrections, and enables voice editing."
        case .verbatim:
            return "Faithful word-for-word transcript with minimal punctuation."
        }
    }
}

public struct VoiceServiceConfig: Codable, Equatable, Sendable {
    public var engine: VoiceEngineKind
    public var baseURLString: String
    public var modelName: String
    public var transcriptionMode: VoiceTranscriptionMode
    public var simplifiedChinesePreferred: Bool
    public var reuseRefineAPIKey: Bool
    public var autoShareToKeyboard: Bool
    public var timeoutSeconds: TimeInterval
    public var adaptiveVocabularyEnabled: Bool

    public init(
        engine: VoiceEngineKind = .geminiLive,
        baseURLString: String = "https://generativelanguage.googleapis.com",
        modelName: String = "gemini-transcribe-live-1",
        transcriptionMode: VoiceTranscriptionMode = .smart,
        simplifiedChinesePreferred: Bool = true,
        reuseRefineAPIKey: Bool = true,
        autoShareToKeyboard: Bool = true,
        timeoutSeconds: TimeInterval = 25,
        adaptiveVocabularyEnabled: Bool = true
    ) {
        self.engine = engine
        self.baseURLString = baseURLString
        self.modelName = modelName
        self.transcriptionMode = transcriptionMode
        self.simplifiedChinesePreferred = simplifiedChinesePreferred
        self.reuseRefineAPIKey = reuseRefineAPIKey
        self.autoShareToKeyboard = autoShareToKeyboard
        self.timeoutSeconds = timeoutSeconds
        self.adaptiveVocabularyEnabled = adaptiveVocabularyEnabled
    }

    public static let iOSDefault = VoiceServiceConfig(
        engine: .geminiLive,
        baseURLString: "https://generativelanguage.googleapis.com",
        modelName: "gemini-transcribe-live-1",
        transcriptionMode: .smart,
        simplifiedChinesePreferred: true,
        reuseRefineAPIKey: true,
        autoShareToKeyboard: true,
        timeoutSeconds: 25,
        adaptiveVocabularyEnabled: true
    )

    public static let macOSDefault = VoiceServiceConfig(
        engine: .geminiLive,
        baseURLString: "https://generativelanguage.googleapis.com",
        modelName: "gemini-transcribe-live-1",
        transcriptionMode: .smart,
        simplifiedChinesePreferred: true,
        reuseRefineAPIKey: true,
        autoShareToKeyboard: false,
        timeoutSeconds: 25,
        adaptiveVocabularyEnabled: true
    )

    public var normalizedBaseURL: URL? {
        guard engine.requiresNetwork else { return nil }
        var trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public var originKey: String? {
        guard let url = normalizedBaseURL else { return nil }
        return EndpointTrust.normalizedOrigin(for: url)
    }

    public var displayDestination: String {
        if !engine.requiresNetwork {
            return "On-Device (Apple Speech)"
        }
        if let origin = originKey {
            return origin
        }
        return baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func validatedURL() throws -> URL {
        guard engine.requiresNetwork else {
            return URL(string: "http://127.0.0.1")!
        }
        guard let url = normalizedBaseURL else {
            throw VoiceError.invalidConfiguration("Enter a valid http:// or https:// voice API URL.")
        }
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw VoiceError.invalidConfiguration("Enter a speech model name.")
        }
        return url
    }

    /// Trims, deduplicates case-insensitively, and caps ranked adaptive vocabulary hints for ASR biasing.
    public static func sanitizedVocabularyHints(_ terms: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(terms.count, limit))

        for raw in terms {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            if seen.insert(term.lowercased()).inserted {
                result.append(term)
                if result.count >= limit { break }
            }
        }
        return result
    }
}

/// Real-time events emitted during a Gemini Live WebSocket voice session.
public enum VoiceStreamEvent: Equatable, Sendable {
    case connected
    case interim(String)
    case finalized(text: String, isCumulativeReplacement: Bool, detectedLanguages: [String])
    case turnComplete
    case goAway(String?)
}

/// Privacy-safe local term extractor combining Apple `NLTagger(.nameType)` entities (on Apple platforms)
/// with minimal structural code-identifier extraction (camelCase, snake_case, kebab-case, filenames,
/// backticks, `@mentions`, technical acronyms). Never transmits surrounding prose, URLs, emails, or secrets.
public enum ContextTermExtractor {
    private static let ignoredAcronyms: Set<String> = [
        "THE", "AND", "FOR", "NOT", "BUT", "YOU", "ARE", "THIS", "THAT", "WITH", "FROM", "HAVE", "ALL", "ONE"
    ]

    private static let secretPrefixes: [String] = [
        "aiza", "sk-", "ghp_", "gho_", "ghu_", "ghs_", "xox", "eyj", "akia", "ya29.", "bearer"
    ]

    /// Strict privacy & sanity firewall applied before any term is stored locally or sent as a biasing hint.
    public static func isSafeVocabularyTerm(_ raw: String) -> Bool {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 2, token.count <= 48 else { return false }
        if token.contains("\n") || token.contains("\r") || token.contains("\t") { return false }

        let lower = token.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") || lower.contains("@") {
            return false
        }
        if secretPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        if SensitiveContextPolicy.isSensitiveFilename(token) {
            return false
        }
        // Reject pure numbers / dates / phone-like strings
        if token.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" || $0 == "/" || $0 == "+" || $0 == " " }) {
            return false
        }
        // Reject UUIDs (8-4-4-4-12 hex)
        if token.count == 36, token.split(separator: "-").map(\.count) == [8, 4, 4, 4, 12],
           token.allSatisfy({ $0 == "-" || $0.isHexDigit }) {
            return false
        }
        // Reject long opaque hex hashes / tokens
        if token.count >= 16, token.allSatisfy({ $0.isHexDigit }) {
            return false
        }
        if token.count > 28, !token.contains(" "), !token.contains("_"), !token.contains("-"), !token.contains(".") {
            return false
        }
        // Keep phrases short (1–4 words max) so both Gemini and Apple biasing stay crisp.
        if token.split(whereSeparator: \.isWhitespace).count > 4 {
            return false
        }
        return true
    }

    /// Minimal structural check for programming identifiers & technical acronyms that `NLTagger` doesn't tag.
    public static func isCodeOrAcronymToken(_ token: String) -> Bool {
        guard isSafeVocabularyTerm(token), !token.contains(" ") else { return false }

        // snake_case or kebab-case (e.g. retry_count, gemini-transcribe-live-1)
        if token.contains("_") || (token.contains("-") && token.contains(where: \.isLetter)) {
            return true
        }

        // Dotted filenames or API tokens (e.g. Info.plist, VoiceRecorder.swift)
        if token.contains(".") && token.contains(where: \.isLetter) {
            let parts = token.split(separator: ".")
            if parts.count >= 2, let last = parts.last, last.count >= 2, last.count <= 8 {
                return true
            }
        }

        // camelCase / PascalCase / mixed-case brand or symbol (e.g. SmallDiff, macOS, iOS, voiceConfigManager)
        let scalars = Array(token.unicodeScalars)
        let hasUpper = scalars.contains(where: { CharacterSet.uppercaseLetters.contains($0) })
        let hasLower = scalars.contains(where: { CharacterSet.lowercaseLetters.contains($0) })
        if hasUpper && hasLower {
            if scalars.dropFirst().contains(where: { CharacterSet.uppercaseLetters.contains($0) }) {
                return true
            }
        }

        // Uppercase acronyms (e.g. PR, API, HUD, ZDR, PCM, AX)
        if hasUpper && !hasLower && token.count >= 2 && token.count <= 8 {
            if token.allSatisfy({ $0.isLetter || $0.isNumber }) && !ignoredAcronyms.contains(token) {
                return true
            }
        }

        return false
    }

    public static func extractTerms(
        from text: String,
        additionalProperNouns: [String] = [],
        limit: Int = 120
    ) -> [String] {
        guard limit > 0 else { return [] }

        var seen = Set<String>()
        var terms: [String] = []

        func appendIfSafe(_ raw: String) {
            let trimmed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ".-_\"'`()[]{}<>,;:!?，。！？；：（）【】《》“”‘’、"))
            guard terms.count < limit, isSafeVocabularyTerm(trimmed) else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                terms.append(trimmed)
            }
        }

        // 1. On-device NLTagger(.nameType) entities (people, orgs, places in EN + ZH) take top priority.
        for noun in additionalProperNouns {
            appendIfSafe(noun)
            if terms.count >= limit { return terms }
        }

        guard !text.isEmpty else { return terms }

        // 2. Backticked inline code symbols (`SpeechAnalyzer`, `customVocabulary`)
        let backtickParts = text.components(separatedBy: "`")
        if backtickParts.count >= 3 {
            for idx in stride(from: 1, to: backtickParts.count - 1, by: 2) {
                let candidate = backtickParts[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.contains(" ") {
                    appendIfSafe(candidate)
                    if terms.count >= limit { return terms }
                }
            }
        }

        // 3. Drop whole whitespace-delimited chunks that look like URLs, emails, or secrets BEFORE splitting,
        //    while safely allowing standalone `@mention` handles (starts with `@` and contains no second `@` or `.`).
        let safeChunks = text
            .components(separatedBy: .whitespacesAndNewlines)
            .compactMap { chunk -> String? in
                guard !chunk.isEmpty else { return nil }
                let lower = chunk.lowercased()
                if lower.contains("://") || lower.hasPrefix("www.") {
                    return nil
                }
                let trimmed = lower.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>,;:"))
                if secretPrefixes.contains(where: { trimmed.hasPrefix($0) }) {
                    return nil
                }
                if chunk.contains("@") {
                    // Only allow standalone @handle mentions (never email addresses like alice@example.com).
                    let stripped = chunk.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>,;:!?，。"))
                    if stripped.hasPrefix("@") && !stripped.dropFirst().contains("@") && !stripped.contains(".") {
                        let handle = String(stripped.dropFirst())
                        appendIfSafe(handle)
                    }
                    return nil
                }
                return chunk
            }

        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ",;:!?()[]{}<>\"'`~@#%^&*+=|/\\，。！？；：（）【】《》“”‘’、"))

        for chunk in safeChunks {
            for raw in chunk.components(separatedBy: separators) {
                let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
                guard isCodeOrAcronymToken(token) else { continue }
                appendIfSafe(token)
                if terms.count >= limit { return terms }
            }
        }
        return terms
    }
}

public struct VoiceTranscriptionResult: Equatable, Sendable {
    public let text: String
    public let detectedLanguages: [String]
    public let latencyMilliseconds: Int
    public let providerLabel: String
    public let audioDurationSeconds: Double

    public init(
        text: String,
        detectedLanguages: [String] = [],
        latencyMilliseconds: Int = 0,
        providerLabel: String,
        audioDurationSeconds: Double
    ) {
        self.text = text
        self.detectedLanguages = detectedLanguages
        self.latencyMilliseconds = latencyMilliseconds
        self.providerLabel = providerLabel
        self.audioDurationSeconds = audioDurationSeconds
    }
}

public enum VoiceError: Error, Equatable, Sendable, LocalizedError {
    case emptyAudio
    case audioTooShort
    case silenceOnly
    case sourceTextTooLarge(maxBytes: Int)
    case invalidConfiguration(String)
    case missingAPIKey(String)
    case unauthorized(String)
    case timeout
    case networkUnavailable(String)
    case webSocketError(String)
    case httpError(statusCode: Int, message: String)
    case emptyTranscript
    case invalidResponse(String)
    case cancelled

    public var isRetryable: Bool {
        switch self {
        case .timeout, .networkUnavailable, .webSocketError, .httpError, .emptyTranscript, .invalidResponse:
            return true
        case .emptyAudio, .audioTooShort, .silenceOnly, .sourceTextTooLarge, .invalidConfiguration, .missingAPIKey, .unauthorized, .cancelled:
            return false
        }
    }

    public var userMessage: String {
        switch self {
        case .emptyAudio:
            return "No audio was captured. Tap Speak and try again."
        case .audioTooShort:
            return "Recording was too short. Hold or speak for at least half a second."
        case .silenceOnly:
            return "No speech detected — skipped sending silence to the cloud."
        case .sourceTextTooLarge(let maxBytes):
            return "Selected text exceeds the \(maxBytes / 1024) KB voice editing limit. Select a shorter passage."
        case .invalidConfiguration(let detail):
            return detail
        case .missingAPIKey(let provider):
            return "Add your \(provider) API key in Voice or Model Settings, or switch to Apple On-Device."
        case .unauthorized(let detail):
            return "Voice API authentication failed: \(detail)"
        case .timeout:
            return "Voice transcription timed out. Check your connection and try again."
        case .networkUnavailable(let detail):
            return detail
        case .webSocketError(let detail):
            return "Live voice stream interrupted: \(detail)"
        case .httpError(let statusCode, let message):
            if message.isEmpty {
                return "Voice API returned HTTP \(statusCode)."
            }
            return "Voice API error (HTTP \(statusCode)): \(message)"
        case .emptyTranscript:
            return "Speech model returned an empty transcript. Try speaking a bit closer to the mic."
        case .invalidResponse(let detail):
            return "Unexpected voice response: \(detail)"
        case .cancelled:
            return "Dictation cancelled."
        }
    }

    public var errorDescription: String? { userMessage }
}
