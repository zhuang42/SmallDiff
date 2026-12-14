import Foundation

/// Speech-to-text provider powering SayKey voice dictation.
public enum VoiceEngineKind: String, Codable, CaseIterable, Identifiable, Sendable, Equatable {
    case openAITranscribe
    case geminiTranscribe
    case openAICompatibleASR
    case appleOnDevice

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAITranscribe:
            return "OpenAI gpt-transcribe"
        case .geminiTranscribe:
            return "Google Gemini Transcribe 1"
        case .openAICompatibleASR:
            return "OpenAI-Compatible ASR"
        case .appleOnDevice:
            return "Apple On-Device (Offline)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .openAITranscribe:
            return "GPT · 中英混杂"
        case .geminiTranscribe:
            return "Gemini · 中英混杂"
        case .openAICompatibleASR:
            return "Cloud ASR · 中英"
        case .appleOnDevice:
            return "On-Device · 离线"
        }
    }

    public var subtitle: String {
        switch self {
        case .openAITranscribe:
            return "ChatGPT Web parity · native ZH+EN code-switching & keywords"
        case .geminiTranscribe:
            return "93 languages · up to 1,000 custom terms · Smart cleanup"
        case .openAICompatibleASR:
            return "Groq Whisper, local whisper.cpp, or custom /audio/transcriptions"
        case .appleOnDevice:
            return "100% offline Apple Speech · single language per turn"
        }
    }

    public var requiresNetwork: Bool {
        self != .appleOnDevice
    }

    public var supportsSmartMode: Bool {
        self == .geminiTranscribe || self == .openAITranscribe
    }

    public var supportsCustomKeywords: Bool {
        self != .appleOnDevice
    }

    public var keyLabel: String {
        switch self {
        case .openAITranscribe:
            return "OpenAI API Key"
        case .geminiTranscribe:
            return "Gemini API Key"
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
            return "Cleans filler words and self-corrections while preserving ZH+EN mix."
        case .verbatim:
            return "Faithful word-for-word transcript with conservative punctuation."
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

public enum VoiceServicePreset: String, CaseIterable, Identifiable, Sendable {
    case openAIGPTTranscribe
    case geminiTranscribe1
    case groqWhisper
    case appleOnDeviceOffline

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAIGPTTranscribe:
            return "OpenAI gpt-transcribe"
        case .geminiTranscribe1:
            return "Gemini Transcribe 1"
        case .groqWhisper:
            return "Groq Whisper Turbo"
        case .appleOnDeviceOffline:
            return "Apple On-Device"
        }
    }

    public func config(preserving existing: VoiceServiceConfig) -> VoiceServiceConfig {
        switch self {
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
                lexicon: existing.lexicon
            )
        case .geminiTranscribe1:
            return VoiceServiceConfig(
                engine: .geminiTranscribe,
                baseURLString: "https://generativelanguage.googleapis.com",
                modelName: "gemini-transcribe-1",
                transcriptionMode: existing.transcriptionMode,
                simplifiedChinesePreferred: existing.simplifiedChinesePreferred,
                reuseRefineAPIKey: false,
                autoShareToKeyboard: existing.autoShareToKeyboard,
                timeoutSeconds: existing.timeoutSeconds,
                lexicon: existing.lexicon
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
                lexicon: existing.lexicon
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
                lexicon: existing.lexicon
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

    public init(
        engine: VoiceEngineKind = .openAITranscribe,
        baseURLString: String = "https://api.openai.com/v1",
        modelName: String = "gpt-transcribe",
        transcriptionMode: VoiceTranscriptionMode = .smart,
        simplifiedChinesePreferred: Bool = true,
        reuseRefineAPIKey: Bool = true,
        autoShareToKeyboard: Bool = true,
        timeoutSeconds: TimeInterval = 25,
        lexicon: [VoiceLexiconEntry] = []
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
    }

    public static let iOSDefault = VoiceServiceConfig(
        engine: .openAITranscribe,
        baseURLString: "https://api.openai.com/v1",
        modelName: "gpt-transcribe",
        transcriptionMode: .smart,
        simplifiedChinesePreferred: true,
        reuseRefineAPIKey: true,
        autoShareToKeyboard: true,
        timeoutSeconds: 25,
        lexicon: []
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
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.engine = try container.decodeIfPresent(VoiceEngineKind.self, forKey: .engine) ?? .openAITranscribe
        self.baseURLString = try container.decodeIfPresent(String.self, forKey: .baseURLString) ?? "https://api.openai.com/v1"
        self.modelName = try container.decodeIfPresent(String.self, forKey: .modelName) ?? "gpt-transcribe"
        self.transcriptionMode = try container.decodeIfPresent(VoiceTranscriptionMode.self, forKey: .transcriptionMode) ?? .smart
        self.simplifiedChinesePreferred = try container.decodeIfPresent(Bool.self, forKey: .simplifiedChinesePreferred) ?? true
        self.reuseRefineAPIKey = try container.decodeIfPresent(Bool.self, forKey: .reuseRefineAPIKey) ?? true
        self.autoShareToKeyboard = try container.decodeIfPresent(Bool.self, forKey: .autoShareToKeyboard) ?? true
        self.timeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? 25
        self.lexicon = try container.decodeIfPresent([VoiceLexiconEntry].self, forKey: .lexicon) ?? []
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

    /// Returns unique, non-empty canonical terms explicitly marked `allowCloud == true`.
    public func cloudApprovedKeywords(limit: Int = 50) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in lexicon where entry.allowCloud {
            let term = entry.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let dedupeKey = term.lowercased()
            if seen.insert(dedupeKey).inserted {
                result.append(term)
                if result.count >= limit { break }
            }
        }
        return result
    }

    /// Bilingual ZH+EN code-switching prompt engineered for `gpt-transcribe` & Whisper-family models.
    /// Explicitly specifies Simplified Chinese when preferred (avoids Traditional Chinese drift)
    /// and preserves English technical terms, acronyms, names, and code identifiers verbatim.
    public func bilingualSystemPrompt() -> String {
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

        let terms = cloudApprovedKeywords(limit: 20)
        if !terms.isEmpty {
            base += " 常用词表参考：" + terms.joined(separator: "、") + "。"
        }
        return base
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
    case invalidConfiguration(String)
    case missingAPIKey(String)
    case unauthorized(String)
    case timeout
    case networkUnavailable(String)
    case httpError(statusCode: Int, message: String)
    case emptyTranscript
    case invalidResponse(String)
    case cancelled

    public var isRetryable: Bool {
        switch self {
        case .timeout, .networkUnavailable, .httpError, .emptyTranscript, .invalidResponse:
            return true
        case .emptyAudio, .audioTooShort, .silenceOnly, .invalidConfiguration, .missingAPIKey, .unauthorized, .cancelled:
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
        case .invalidConfiguration(let detail):
            return detail
        case .missingAPIKey(let provider):
            return "Add your \(provider) API key in Model → Voice Settings, or switch to Apple On-Device."
        case .unauthorized(let detail):
            return "Voice API authentication failed: \(detail)"
        case .timeout:
            return "Voice transcription timed out. Check your connection and try again."
        case .networkUnavailable(let detail):
            return detail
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
