import Foundation

/// Speech-to-text provider powering SayKey voice dictation & single-pass voice editing.
public enum VoiceEngineKind: String, Codable, CaseIterable, Identifiable, Sendable, Equatable {
    case geminiLive
    case geminiTranscribe
    case openAITranscribe
    case openAICompatibleASR
    case appleOnDevice

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .geminiLive:
            return "Google Gemini Live 1"
        case .geminiTranscribe:
            return "Google Gemini Transcribe 1"
        case .openAITranscribe:
            return "OpenAI gpt-transcribe"
        case .openAICompatibleASR:
            return "OpenAI-Compatible ASR"
        case .appleOnDevice:
            return "Apple On-Device (Offline)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .geminiLive:
            return "Gemini Live · 实时"
        case .geminiTranscribe:
            return "Gemini 1 · 中英混杂"
        case .openAITranscribe:
            return "GPT · 中英混杂"
        case .openAICompatibleASR:
            return "Cloud ASR · 中英"
        case .appleOnDevice:
            return "On-Device · 离线"
        }
    }

    public var subtitle: String {
        switch self {
        case .geminiLive:
            return "Real-time WebSocket streaming · 88-lang ZH+EN · single-pass voice edit"
        case .geminiTranscribe:
            return "93 languages · Zero Data Retention · 1,000 custom terms & voice edit"
        case .openAITranscribe:
            return "ChatGPT Web parity · native ZH+EN code-switching & keywords"
        case .openAICompatibleASR:
            return "Groq Whisper, local whisper.cpp, or custom /audio/transcriptions"
        case .appleOnDevice:
            return "100% offline Apple SpeechAnalyzer / Speech · zero API key"
        }
    }

    public var requiresNetwork: Bool {
        self != .appleOnDevice
    }

    public var isGoogleGemini: Bool {
        self == .geminiLive || self == .geminiTranscribe
    }

    public var supportsLiveStreaming: Bool {
        self == .geminiLive
    }

    public var supportsVoiceEditing: Bool {
        self == .geminiLive || self == .geminiTranscribe
    }

    public var supportsSmartMode: Bool {
        self == .geminiLive || self == .geminiTranscribe || self == .openAITranscribe
    }

    public var supportsCustomKeywords: Bool {
        true
    }

    public var keyLabel: String {
        switch self {
        case .geminiLive, .geminiTranscribe:
            return "Gemini API Key"
        case .openAITranscribe:
            return "OpenAI API Key"
        case .openAICompatibleASR:
            return "API Key (Optional for local)"
        case .appleOnDevice:
            return "No API Key Required"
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

/// User-confirmed personal vocabulary term (names, projects, technical identifiers).
/// Honors SayKey PRD §6: per-term `allowCloud` controls whether the term may be sent as a cloud hint.
public struct VoiceLexiconEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var canonical: String
    public var aliases: [String]
    public var allowCloud: Bool

    public init(
        id: UUID = UUID(),
        canonical: String,
        aliases: [String] = [],
        allowCloud: Bool = true
    ) {
        self.id = id
        self.canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        self.aliases = aliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.allowCloud = allowCloud
    }

    public static let starterSamples: [VoiceLexiconEntry] = [
        VoiceLexiconEntry(canonical: "SmallDiff", aliases: ["small diff"], allowCloud: true),
        VoiceLexiconEntry(canonical: "QuickNote", aliases: ["quick note"], allowCloud: true),
        VoiceLexiconEntry(canonical: "PR", aliases: [], allowCloud: true),
        VoiceLexiconEntry(canonical: "Xcode", aliases: ["x code"], allowCloud: true)
    ]
}

public enum VoiceTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case holdRightOption
    case holdFn
    case toggleShortcutOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .holdRightOption:
            return "Hold Right ⌥"
        case .holdFn:
            return "Hold Fn (🌐)"
        case .toggleShortcutOnly:
            return "⌥⇧V Only"
        }
    }

    public var shortKeyLabel: String {
        switch self {
        case .holdRightOption:
            return "Right ⌥"
        case .holdFn:
            return "Fn"
        case .toggleShortcutOnly:
            return "⌥ ⇧ V"
        }
    }

    public var shortDescription: String {
        switch self {
        case .holdRightOption:
            return "Hold Right Option to dictate, release to insert (⌥⇧V also toggles)."
        case .holdFn:
            return "Hold Fn / Globe key to dictate, release to insert (⌥⇧V also toggles)."
        case .toggleShortcutOnly:
            return "Press ⌥⇧V to start and ↩ or ⌥⇧V to insert."
        }
    }
}

public enum VoiceServicePreset: String, CaseIterable, Identifiable, Sendable {
    case geminiLive1
    case geminiTranscribe1
    case openAIGPTTranscribe
    case groqWhisper
    case appleOnDeviceOffline

    /// Focused active SayKey dictation engines shown in macOS & iOS Settings:
    /// Google Gemini Transcribe Live 1 (exact Antigravity Voice Dictation engine) + Apple On-Device.
    public static let focusedPresets: [VoiceServicePreset] = [
        .geminiLive1,
        .appleOnDeviceOffline
    ]

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .geminiLive1:
            return "Gemini Live 1"
        case .geminiTranscribe1:
            return "Gemini 1 Batch"
        case .openAIGPTTranscribe:
            return "OpenAI gpt-transcribe"
        case .groqWhisper:
            return "Groq Whisper Turbo"
        case .appleOnDeviceOffline:
            return "Apple On-Device"
        }
    }

    public func config(preserving existing: VoiceServiceConfig) -> VoiceServiceConfig {
        switch self {
        case .geminiLive1:
            return VoiceServiceConfig(
                engine: .geminiLive,
                baseURLString: "https://generativelanguage.googleapis.com",
                modelName: "gemini-transcribe-live-1",
                transcriptionMode: existing.transcriptionMode,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: true,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                lexicon: existing.lexicon,
                triggerMode: existing.triggerMode,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
        case .geminiTranscribe1:
            return VoiceServiceConfig(
                engine: .geminiTranscribe,
                baseURLString: "https://generativelanguage.googleapis.com",
                modelName: "gemini-transcribe-1",
                transcriptionMode: existing.transcriptionMode,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: true,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                lexicon: existing.lexicon,
                triggerMode: existing.triggerMode,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
        case .openAIGPTTranscribe:
            return VoiceServiceConfig(
                engine: .openAITranscribe,
                baseURLString: "https://api.openai.com/v1",
                modelName: "gpt-transcribe",
                transcriptionMode: existing.transcriptionMode,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: true,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                lexicon: existing.lexicon,
                triggerMode: existing.triggerMode,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
        case .groqWhisper:
            return VoiceServiceConfig(
                engine: .openAICompatibleASR,
                baseURLString: "https://api.groq.com/openai/v1",
                modelName: "whisper-large-v3-turbo",
                transcriptionMode: .verbatim,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: false,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                lexicon: existing.lexicon,
                triggerMode: existing.triggerMode,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
        case .appleOnDeviceOffline:
            return VoiceServiceConfig(
                engine: .appleOnDevice,
                baseURLString: "apple://on-device",
                modelName: "Apple Speech (On-Device)",
                transcriptionMode: .verbatim,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: false,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                lexicon: existing.lexicon,
                triggerMode: existing.triggerMode,
                adaptiveVocabularyEnabled: existing.adaptiveVocabularyEnabled
            )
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
    public var lexicon: [VoiceLexiconEntry]
    public var triggerMode: VoiceTriggerMode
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
        lexicon: [VoiceLexiconEntry] = [],
        triggerMode: VoiceTriggerMode = .holdRightOption,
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
        self.lexicon = lexicon
        self.triggerMode = triggerMode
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
        lexicon: [],
        triggerMode: .toggleShortcutOnly,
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
        lexicon: [],
        triggerMode: .holdRightOption,
        adaptiveVocabularyEnabled: true
    )

    private enum CodingKeys: String, CodingKey {
        case engine
        case baseURLString
        case modelName
        case transcriptionMode
        case simplifiedChinesePreferred
        case reuseRefineAPIKey
        case autoShareToKeyboard
        case timeoutSeconds
        case lexicon
        case triggerMode
        case adaptiveVocabularyEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.engine = try container.decodeIfPresent(VoiceEngineKind.self, forKey: .engine) ?? .geminiLive
        self.baseURLString = try container.decodeIfPresent(String.self, forKey: .baseURLString) ?? "https://generativelanguage.googleapis.com"
        self.modelName = try container.decodeIfPresent(String.self, forKey: .modelName) ?? "gemini-transcribe-live-1"
        self.transcriptionMode = try container.decodeIfPresent(VoiceTranscriptionMode.self, forKey: .transcriptionMode) ?? .smart
        self.simplifiedChinesePreferred = try container.decodeIfPresent(Bool.self, forKey: .simplifiedChinesePreferred) ?? true
        self.reuseRefineAPIKey = try container.decodeIfPresent(Bool.self, forKey: .reuseRefineAPIKey) ?? true
        self.autoShareToKeyboard = try container.decodeIfPresent(Bool.self, forKey: .autoShareToKeyboard) ?? true
        self.timeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? 25
        self.lexicon = try container.decodeIfPresent([VoiceLexiconEntry].self, forKey: .lexicon) ?? []
        self.triggerMode = try container.decodeIfPresent(VoiceTriggerMode.self, forKey: .triggerMode) ?? .holdRightOption
        self.adaptiveVocabularyEnabled = try container.decodeIfPresent(Bool.self, forKey: .adaptiveVocabularyEnabled) ?? true
    }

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

    /// Returns unique, non-empty biasing terms, placing any legacy manually-confirmed `lexicon`
    /// entries (`allowCloud == true`) followed by context-ranked adaptive terms (for zero-config users
    /// with an empty manual lexicon, ranked adaptive terms occupy positions 0..<limit).
    public func cloudApprovedKeywords(mergingContextTerms contextTerms: [String] = [], limit: Int = 50) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        func appendIfNew(_ raw: String) {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, result.count < limit else { return }
            if seen.insert(term.lowercased()).inserted {
                result.append(term)
            }
        }

        for entry in lexicon where entry.allowCloud {
            appendIfNew(entry.canonical)
            if result.count >= limit { break }
        }
        for term in contextTerms {
            appendIfNew(term)
            if result.count >= limit { break }
        }
        return result
    }

    /// Bilingual ZH+EN code-switching prompt engineered for `gpt-transcribe` & Whisper-family models.
    /// Explicitly specifies Simplified Chinese when preferred (avoids Traditional Chinese drift)
    /// and preserves English technical terms, acronyms, names, and code identifiers verbatim.
    public func bilingualSystemPrompt(contextTerms: [String] = []) -> String {
        let scriptDirective = simplifiedChinesePreferred
            ? "请使用简体中文"
            : "保持口述中文习惯"
        let modeDirective: String
        switch transcriptionMode {
        case .smart:
            modeDirective = "自然去除口头禅和明显自我纠正，保留原意、否定词与数字。"
        case .verbatim:
            modeDirective = "忠实逐字转写，仅添加必要标点，不要改写或翻译。"
        }
        var base = "以下是中英混杂的日常与技术口述。\(scriptDirective)，完整保留原有英文单词、缩写、人名、项目名和代码标识符，不要把英文翻译成中文，也不要把中文翻译成英文。\(modeDirective)"

        let terms = cloudApprovedKeywords(mergingContextTerms: contextTerms, limit: 20)
        if !terms.isEmpty {
            base += " 常用词表参考：" + terms.joined(separator: "、") + "。"
        }
        return base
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
