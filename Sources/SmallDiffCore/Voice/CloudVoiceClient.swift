import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol VoiceTranscriptionClient: Sendable {
    func transcribe(
        audioWAVData: Data,
        audioDurationSeconds: Double,
        config: VoiceServiceConfig,
        apiKey: String?,
        sourceText: String?,
        contextTerms: [String]
    ) async throws -> VoiceTranscriptionResult

    func testVoiceConnection(
        config: VoiceServiceConfig,
        apiKey: String?
    ) async throws -> ConnectionTestResult
}

public extension VoiceTranscriptionClient {
    func transcribe(
        audioWAVData: Data,
        audioDurationSeconds: Double,
        config: VoiceServiceConfig,
        apiKey: String?
    ) async throws -> VoiceTranscriptionResult {
        try await transcribe(
            audioWAVData: audioWAVData,
            audioDurationSeconds: audioDurationSeconds,
            config: config,
            apiKey: apiKey,
            sourceText: nil,
            contextTerms: []
        )
    }
}

/// Cloud bilingual (Chinese + English code-switching) speech-to-text & single-pass voice editing client.
/// Supports:
/// 1. Google `gemini-transcribe-1` (`POST /v1beta/interactions` with `store: false, background: false` ZDR, `custom_vocabulary`, Smart/Verbatim mode, and `source_text` single-pass voice editing; also acts as automatic unary fallback for `gemini-transcribe-live-1`)
/// 2. OpenAI `gpt-transcribe` (`POST /v1/audio/transcriptions` with `languages[]=["zh","en"]`, `keywords[]`, and Simplified Chinese prompt)
/// 3. Any OpenAI-compatible ASR endpoint (Groq Whisper, local whisper.cpp, self-hosted gateway)
public final class CloudVoiceClient: VoiceTranscriptionClient, Sendable {
    public static let maxSourceTextBytes: Int = 65_536

    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    public func transcribe(
        audioWAVData: Data,
        audioDurationSeconds: Double,
        config: VoiceServiceConfig,
        apiKey: String?,
        sourceText: String? = nil,
        contextTerms: [String] = []
    ) async throws -> VoiceTranscriptionResult {
        guard audioWAVData.count > WAVEncoder.headerByteCount else {
            throw VoiceError.emptyAudio
        }
        guard config.engine.requiresNetwork else {
            throw VoiceError.invalidConfiguration("Apple On-Device speech runs directly on device without CloudVoiceClient.")
        }
        if let sourceText, sourceText.utf8.count > Self.maxSourceTextBytes {
            throw VoiceError.sourceTextTooLarge(maxBytes: Self.maxSourceTextBytes)
        }

        let baseURL = try config.validatedURL()
        let cleanedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let locality = EndpointTrust.classify(url: baseURL)

        if locality == .external && (cleanedKey == nil || cleanedKey?.isEmpty == true) {
            throw VoiceError.missingAPIKey(config.engine.displayName)
        }

        let startedAt = Date()
        switch config.engine {
        case .openAITranscribe, .openAICompatibleASR:
            return try await transcribeViaOpenAI(
                audioWAVData: audioWAVData,
                audioDurationSeconds: audioDurationSeconds,
                baseURL: baseURL,
                config: config,
                apiKey: cleanedKey,
                contextTerms: contextTerms,
                startedAt: startedAt
            )
        case .geminiTranscribe, .geminiLive:
            return try await transcribeViaGemini(
                audioWAVData: audioWAVData,
                audioDurationSeconds: audioDurationSeconds,
                baseURL: baseURL,
                config: config,
                apiKey: cleanedKey,
                sourceText: sourceText,
                contextTerms: contextTerms,
                startedAt: startedAt
            )
        case .appleOnDevice:
            throw VoiceError.invalidConfiguration("Apple On-Device speech runs locally on device.")
        }
    }

    public func testVoiceConnection(
        config: VoiceServiceConfig,
        apiKey: String?
    ) async throws -> ConnectionTestResult {
        guard config.engine.requiresNetwork else {
            return ConnectionTestResult(
                endpointDescription: "On-Device (Apple Speech)",
                modelName: config.modelName,
                locality: .loopback,
                detail: "Apple On-Device speech is ready offline.",
                latencyMilliseconds: 0
            )
        }

        let baseURL = try config.validatedURL()
        let locality = EndpointTrust.classify(url: baseURL)
        let cleanedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if locality == .external && (cleanedKey == nil || cleanedKey?.isEmpty == true) {
            throw VoiceError.missingAPIKey(config.engine.displayName)
        }

        let startedAt = Date()
        let timeout = min(config.timeoutSeconds, 12)

        switch config.engine {
        case .openAITranscribe, .openAICompatibleASR:
            let modelsURL = openAIEndpoint(baseURL: baseURL, resource: "models")
            var request = URLRequest(url: modelsURL)
            request.httpMethod = "GET"
            if let cleanedKey, !cleanedKey.isEmpty {
                request.setValue("Bearer \(cleanedKey)", forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await sendMapped(request, timeout: timeout)
            try validateHTTPStatus(response: response, data: data)
            let latency = Int(Date().timeIntervalSince(startedAt) * 1000)
            return ConnectionTestResult(
                endpointDescription: config.displayDestination,
                modelName: config.modelName,
                locality: locality,
                detail: "Voice API verified (\(config.modelName)).",
                latencyMilliseconds: latency
            )

        case .geminiLive, .geminiTranscribe:
            let modelID = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            let checkURL = geminiModelCheckURL(baseURL: baseURL, modelName: modelID)
            var request = URLRequest(url: checkURL)
            request.httpMethod = "GET"
            if let cleanedKey, !cleanedKey.isEmpty {
                request.setValue(cleanedKey, forHTTPHeaderField: "x-goog-api-key")
            }
            let (data, response) = try await sendMapped(request, timeout: timeout)
            try validateHTTPStatus(response: response, data: data)
            let latency = Int(Date().timeIntervalSince(startedAt) * 1000)
            let label = config.engine == .geminiLive ? "Gemini Live API verified" : "Gemini Transcribe API verified"
            return ConnectionTestResult(
                endpointDescription: config.displayDestination,
                modelName: modelID,
                locality: locality,
                detail: "\(label) (\(modelID)).",
                latencyMilliseconds: latency
            )

        case .appleOnDevice:
            return ConnectionTestResult(
                endpointDescription: "On-Device (Apple Speech)",
                modelName: config.modelName,
                locality: .loopback,
                detail: "Apple On-Device speech is ready offline.",
                latencyMilliseconds: 0
            )
        }
    }

    // MARK: - OpenAI gpt-transcribe / OpenAI-Compatible Multipart Upload

    private func transcribeViaOpenAI(
        audioWAVData: Data,
        audioDurationSeconds: Double,
        baseURL: URL,
        config: VoiceServiceConfig,
        apiKey: String?,
        contextTerms: [String],
        startedAt: Date
    ) async throws -> VoiceTranscriptionResult {
        let endpoint = openAIEndpoint(baseURL: baseURL, resource: "audio/transcriptions")
        let boundary = "SmallDiffVoice-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = Data()

        appendFormField(name: "model", value: model, boundary: boundary, to: &body)
        // IMPORTANT: `gpt-transcribe` only supports `response_format = "json"`.
        appendFormField(name: "response_format", value: "json", boundary: boundary, to: &body)
        appendFormField(name: "prompt", value: config.bilingualSystemPrompt(contextTerms: contextTerms), boundary: boundary, to: &body)

        // Native `gpt-transcribe` multi-language & custom keyword hints for ZH+EN code-switching.
        let supportsGPTTranscribeParams = config.engine == .openAITranscribe
            || model.lowercased().hasPrefix("gpt-transcribe")
        if supportsGPTTranscribeParams {
            appendFormField(name: "languages[]", value: "zh", boundary: boundary, to: &body)
            appendFormField(name: "languages[]", value: "en", boundary: boundary, to: &body)

            for keyword in config.cloudApprovedKeywords(mergingContextTerms: contextTerms, limit: 50) {
                appendFormField(name: "keywords[]", value: keyword, boundary: boundary, to: &body)
            }
        }

        appendFileField(
            name: "file",
            filename: "dictation.wav",
            mimeType: "audio/wav",
            fileData: audioWAVData,
            boundary: boundary,
            to: &body
        )
        body.append(Data("--\(boundary)--\r\n".utf8))
        request.httpBody = body

        let (data, response) = try await sendMapped(request, timeout: config.timeoutSeconds)
        try validateHTTPStatus(response: response, data: data)

        let parsed = try parseOpenAITranscriptionResponse(data)
        let cleaned = sanitizeTranscript(parsed.text, audioDurationSeconds: audioDurationSeconds)
        guard !cleaned.isEmpty else {
            throw VoiceError.emptyTranscript
        }

        let latency = Int(Date().timeIntervalSince(startedAt) * 1000)
        return VoiceTranscriptionResult(
            text: cleaned,
            detectedLanguages: parsed.languages,
            latencyMilliseconds: latency,
            providerLabel: config.engine.displayName,
            audioDurationSeconds: audioDurationSeconds
        )
    }

    private func parseOpenAITranscriptionResponse(_ data: Data) throws -> (text: String, languages: [String]) {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let text = json["text"] as? String {
                let langs = (json["languages"] as? [String]) ?? []
                return (text, langs)
            }
            if let errorObj = json["error"] as? [String: Any],
               let msg = errorObj["message"] as? String {
                throw VoiceError.invalidResponse(msg)
            }
        }
        // Fallback if a custom OpenAI-compatible gateway returned plain text despite json format.
        if let rawText = String(data: data, encoding: .utf8) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.hasPrefix("{") {
                return (trimmed, [])
            }
        }
        throw VoiceError.invalidResponse("Response JSON did not contain a `text` field.")
    }

    // MARK: - Google Gemini Transcribe 1 (`/v1beta/interactions`)

    private func transcribeViaGemini(
        audioWAVData: Data,
        audioDurationSeconds: Double,
        baseURL: URL,
        config: VoiceServiceConfig,
        apiKey: String?,
        sourceText: String?,
        contextTerms: [String],
        startedAt: Date
    ) async throws -> VoiceTranscriptionResult {
        let endpoint = geminiInteractionsURL(baseURL: baseURL)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        }

        // If invoked as a unary fallback from `.geminiLive`, route to the batch `gemini-transcribe-1` model.
        let rawModel = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel: String
        if config.engine == .geminiLive && rawModel.contains("live") {
            effectiveModel = "gemini-transcribe-1"
        } else {
            effectiveModel = rawModel
        }

        var modeObject: [String: Any] = [
            "type": config.transcriptionMode == .smart ? "smart" : "verbatim"
        ]
        let trimmedSource = sourceText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isVoiceEdit = config.transcriptionMode == .smart && (trimmedSource?.isEmpty == false)
        if isVoiceEdit, let sourceText {
            modeObject["source_text"] = sourceText
        }

        var transcriptionConfig: [String: Any] = [
            "mode": modeObject
        ]

        // Omit `language_codes` for Gemini Transcribe 1's automatic 93-language ZH+EN code-switching.
        let customTerms = config.cloudApprovedKeywords(mergingContextTerms: contextTerms, limit: 1_000)
        if !customTerms.isEmpty {
            transcriptionConfig["custom_vocabulary"] = customTerms
        }

        let payload: [String: Any] = [
            "model": effectiveModel,
            "store": false,
            "background": false,
            "input": [
                [
                    "type": "audio",
                    "data": audioWAVData.base64EncodedString(),
                    "mime_type": "audio/wav"
                ]
            ],
            "generation_config": [
                "transcription_config": transcriptionConfig
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await sendMapped(request, timeout: config.timeoutSeconds)
        try validateHTTPStatus(response: response, data: data)

        let extracted = try parseGeminiInteractionsResponse(data, allowEmpty: isVoiceEdit)
        let cleaned = isVoiceEdit
            ? extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
            : sanitizeTranscript(extracted.text, audioDurationSeconds: audioDurationSeconds)
        if !isVoiceEdit && cleaned.isEmpty {
            throw VoiceError.emptyTranscript
        }

        let latency = Int(Date().timeIntervalSince(startedAt) * 1000)
        return VoiceTranscriptionResult(
            text: cleaned,
            detectedLanguages: extracted.languages,
            latencyMilliseconds: latency,
            providerLabel: config.engine == .geminiLive ? "Google Gemini Transcribe 1 (Fallback)" : config.engine.displayName,
            audioDurationSeconds: audioDurationSeconds
        )
    }

    private func parseGeminiInteractionsResponse(_ data: Data, allowEmpty: Bool = false) throws -> (text: String, languages: [String]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VoiceError.invalidResponse("Gemini response was not valid JSON.")
        }

        var languages: [String] = []
        if let detected = root["detected_languages"] as? [String] {
            languages = detected
        } else if let langCodes = root["language_codes"] as? [String] {
            languages = langCodes
        }

        // Shape 1: top-level `output_text` or `text`
        if let direct = root["output_text"] as? String,
           !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (direct, languages)
        }
        if let direct = root["text"] as? String,
           !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (direct, languages)
        }

        // Shape 2: `outputs` array with `{ "type": "text", "text": "..." }` or nested `content`
        if let outputs = root["outputs"] as? [[String: Any]] {
            let joined = extractTextFromContentArray(outputs)
            if !joined.isEmpty {
                return (joined, languages)
            }
        }

        // Shape 3: `steps` array with nested `content` items
        if let steps = root["steps"] as? [[String: Any]] {
            var chunks: [String] = []
            for step in steps {
                if let content = step["content"] as? [[String: Any]] {
                    let part = extractTextFromContentArray(content)
                    if !part.isEmpty { chunks.append(part) }
                } else if let text = step["text"] as? String,
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    chunks.append(text)
                }
            }
            let joined = chunks.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                return (joined, languages)
            }
        }

        if allowEmpty && (root["outputs"] != nil || root["output_text"] != nil || root["text"] != nil) {
            return ("", languages)
        }

        throw VoiceError.invalidResponse("Gemini transcription response did not include transcript text.")
    }

    private func extractTextFromContentArray(_ items: [[String: Any]]) -> String {
        var chunks: [String] = []
        for item in items {
            if let text = item["text"] as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    chunks.append(trimmed)
                }
            } else if let nested = item["content"] as? [[String: Any]] {
                let inner = extractTextFromContentArray(nested)
                if !inner.isEmpty {
                    chunks.append(inner)
                }
            }
        }
        return chunks.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Helpers

    private func sendMapped(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request, timeout: timeout)
        } catch let refineError as RefineError {
            throw mapRefineTransportError(refineError)
        } catch is CancellationError {
            throw VoiceError.cancelled
        } catch {
            throw VoiceError.networkUnavailable(error.localizedDescription)
        }
    }

    private func mapRefineTransportError(_ error: RefineError) -> VoiceError {
        switch error {
        case .cancelled:
            return .cancelled
        case .timeout:
            return .timeout
        case .localNetworkUnavailable(let msg), .networkUnavailable(let msg):
            return .networkUnavailable(msg)
        case .invalidResponse(let msg):
            return .invalidResponse(msg)
        default:
            return .networkUnavailable(error.userMessage)
        }
    }

    private func validateHTTPStatus(response: HTTPURLResponse, data: Data) throws {
        guard (200...299).contains(response.statusCode) else {
            let message = extractServerErrorMessage(from: data)
            if response.statusCode == 401 || response.statusCode == 403 {
                throw VoiceError.unauthorized(message.isEmpty ? "Check your API key." : message)
            }
            throw VoiceError.httpError(statusCode: response.statusCode, message: message)
        }
    }

    private func extractServerErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorObj = json["error"] as? [String: Any],
               let msg = errorObj["message"] as? String {
                return msg
            }
            if let msg = json["message"] as? String {
                return msg
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        }
        return ""
    }

    private func sanitizeTranscript(_ raw: String, audioDurationSeconds: Double) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // Strip punctuation-only artifacts.
        let strippedScalars = trimmed.unicodeScalars.filter {
            !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        guard !strippedScalars.isEmpty else { return "" }

        // Reject common Whisper/ASR subtitle hallucination echoes on sub-1.2s clips.
        if audioDurationSeconds < 1.2 {
            let lower = trimmed.lowercased()
            let hallucinationEchoes: Set<String> = [
                "thank you.",
                "thanks for watching.",
                "thank you for watching.",
                "subtitles by",
                "请不吝点赞 订阅 转发 打赏支持明镜与点点栏目",
                "谢谢观看",
                "感谢收看",
                "字幕由"
            ]
            if hallucinationEchoes.contains(lower) || hallucinationEchoes.contains(where: { lower.hasPrefix($0) }) {
                return ""
            }
        }

        return trimmed
    }

    private func openAIEndpoint(baseURL: URL, resource: String) -> URL {
        let path = baseURL.path
        if path.isEmpty || path == "/" {
            return baseURL.appendingPathComponent("v1").appendingPathComponent(resource)
        }
        return baseURL.appendingPathComponent(resource)
    }

    private func geminiInteractionsURL(baseURL: URL) -> URL {
        let path = baseURL.path
        if path.contains("v1beta") {
            return baseURL.appendingPathComponent("interactions")
        }
        return baseURL.appendingPathComponent("v1beta").appendingPathComponent("interactions")
    }

    private func geminiModelCheckURL(baseURL: URL, modelName: String) -> URL {
        let sanitizedModel = modelName.hasPrefix("models/") ? String(modelName.dropFirst(7)) : modelName
        let path = baseURL.path
        if path.contains("v1beta") {
            return baseURL.appendingPathComponent("models").appendingPathComponent(sanitizedModel)
        }
        return baseURL.appendingPathComponent("v1beta").appendingPathComponent("models").appendingPathComponent(sanitizedModel)
    }

    private func appendFormField(name: String, value: String, boundary: String, to body: inout Data) {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
        body.append(Data("\(value)\r\n".utf8))
    }

    private func appendFileField(
        name: String,
        filename: String,
        mimeType: String,
        fileData: Data,
        boundary: String,
        to body: inout Data
    ) {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n".utf8))
    }
}
