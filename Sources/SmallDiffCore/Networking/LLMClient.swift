import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol RefineServiceClient: Sendable {
    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome
    func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome
    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult
    func listModels(config: ServiceConfig, apiKey: String?) async throws -> [DiscoveredModel]
}

public extension RefineServiceClient {
    func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await refine(selectedText: selectedText, config: config, apiKey: apiKey)
    }

    func listModels(config: ServiceConfig, apiKey: String?) async throws -> [DiscoveredModel] {
        []
    }
}

public final class LLMClient: RefineServiceClient, Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    /// Sends ONLY `selectedText` to the configured LLM endpoint using `config.defaultStyle`.
    public func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await refine(selectedText: selectedText, style: config.defaultStyle, config: config, apiKey: apiKey)
    }

    /// Sends ONLY `selectedText` to the configured LLM endpoint with an explicit `RefineStyle` (`minimal` or `native`).
    public func refine(
        selectedText: String,
        style: RefineStyle,
        config: ServiceConfig,
        apiKey: String?
    ) async throws -> RefineOutcome {
        guard !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RefineError.emptySelection
        }
        guard config.provider.requiresNetworkEndpoint else {
            throw RefineError.invalidConfiguration("Apple Intelligence on-device provider is only available on macOS 26+.")
        }

        let baseURL = try config.validatedURL()
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)

        switch config.provider {
        case .ollama:
            return try await refineViaOllama(
                selectedText: selectedText,
                style: style,
                baseURL: baseURL,
                model: model,
                timeout: config.timeoutSeconds,
                apiKey: apiKey
            )
        case .openAICompatible:
            return try await refineViaOpenAI(
                selectedText: selectedText,
                style: style,
                baseURL: baseURL,
                model: model,
                timeout: config.timeoutSeconds,
                apiKey: apiKey
            )
        case .appleOnDevice:
            throw RefineError.invalidConfiguration("Apple Intelligence on-device provider requires MacHybridRefineClient.")
        }
    }

    public func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        guard config.provider.requiresNetworkEndpoint else {
            throw RefineError.invalidConfiguration("Apple Intelligence on-device provider is only available on macOS 26+.")
        }
        let baseURL = try config.validatedURL()
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let locality = EndpointTrust.classify(url: baseURL)
        let startedAt = Date()

        switch config.provider {
        case .ollama:
            return try await testOllamaConnection(
                baseURL: baseURL,
                model: model,
                locality: locality,
                timeout: min(config.timeoutSeconds, 10),
                apiKey: apiKey,
                startedAt: startedAt
            )
        case .openAICompatible:
            return try await testOpenAIConnection(
                baseURL: baseURL,
                model: model,
                locality: locality,
                timeout: min(config.timeoutSeconds, 10),
                apiKey: apiKey,
                startedAt: startedAt
            )
        case .appleOnDevice:
            throw RefineError.invalidConfiguration("Apple Intelligence on-device provider requires MacHybridRefineClient.")
        }
    }

    /// Dynamically discovers available models from Ollama (`/api/tags`) or OpenAI-compatible (`/v1/models`).
    public func listModels(config: ServiceConfig, apiKey: String?) async throws -> [DiscoveredModel] {
        switch config.provider {
        case .appleOnDevice:
            return [DiscoveredModel(id: "Apple System Language Model", detail: "On-Device")]
        case .ollama:
            guard let baseURL = config.normalizedBaseURL else {
                throw RefineError.invalidConfiguration("Enter a valid Ollama server URL first.")
            }
            return try await listOllamaModels(
                baseURL: baseURL,
                timeout: min(config.timeoutSeconds, 10),
                apiKey: apiKey
            )
        case .openAICompatible:
            guard let baseURL = config.normalizedBaseURL else {
                throw RefineError.invalidConfiguration("Enter a valid API server URL first.")
            }
            return try await listOpenAIModels(
                baseURL: baseURL,
                timeout: min(config.timeoutSeconds, 10),
                apiKey: apiKey
            )
        }
    }

    // MARK: - Ollama

    private func ollamaURL(base: URL, path: String) -> URL {
        let raw = base.absoluteString
        if raw.hasSuffix(path) {
            return base
        }
        if raw.hasSuffix("/v1") {
            let trimmed = String(raw.dropLast(3))
            return URL(string: trimmed + path) ?? base.appendingPathComponent(path)
        }
        return URL(string: raw + path) ?? base.appendingPathComponent(path)
    }

    private struct OllamaTagsResponse: Decodable {
        struct Details: Decodable {
            let parameter_size: String?
        }
        struct ModelItem: Decodable {
            let name: String
            let size: Int64?
            let details: Details?
        }
        let models: [ModelItem]?
    }

    private func listOllamaModels(
        baseURL: URL,
        timeout: TimeInterval,
        apiKey: String?
    ) async throws -> [DiscoveredModel] {
        let tagsURL = ollamaURL(base: baseURL, path: "/api/tags")
        var request = URLRequest(url: tagsURL)
        request.httpMethod = "GET"
        applyAuthHeader(to: &request, apiKey: apiKey)

        let (data, response) = try await transport.send(request, timeout: timeout)
        try validateHTTPStatus(response: response, data: data)

        guard let decoded = try? JSONDecoder().decode(OllamaTagsResponse.self, from: data) else {
            throw RefineError.invalidResponse("Connected, but response was not valid Ollama /api/tags JSON.")
        }

        let items = decoded.models ?? []
        return items.map { item in
            var parts: [String] = []
            if let param = item.details?.parameter_size, !param.isEmpty {
                parts.append(param)
            }
            if let size = item.size, size > 0 {
                parts.append(Self.formatByteSize(size))
            }
            return DiscoveredModel(
                id: item.name,
                detail: parts.isEmpty ? nil : parts.joined(separator: " • ")
            )
        }
        .sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    private func testOllamaConnection(
        baseURL: URL,
        model: String,
        locality: EndpointLocality,
        timeout: TimeInterval,
        apiKey: String?,
        startedAt: Date
    ) async throws -> ConnectionTestResult {
        let models = try await listOllamaModels(baseURL: baseURL, timeout: timeout, apiKey: apiKey)
        let names = models.map(\.id)
        let matched = names.contains { candidate in
            candidate == model || candidate == "\(model):latest" || candidate.split(separator: ":").first.map(String.init) == model
        }
        guard matched else {
            let availableHint = names.isEmpty
                ? "No local models found. Run `ollama pull \(model)`."
                : "Model '\(model)' not found. Available: \(names.prefix(4).joined(separator: ", "))."
            throw RefineError.invalidConfiguration(availableHint)
        }

        let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
        return ConnectionTestResult(
            endpointDescription: EndpointTrust.normalizedOrigin(for: baseURL) ?? baseURL.absoluteString,
            modelName: model,
            locality: locality,
            detail: "Connected to Ollama (\(model)) • \(elapsedMs) ms.",
            latencyMilliseconds: elapsedMs
        )
    }

    private func refineViaOllama(
        selectedText: String,
        style: RefineStyle,
        baseURL: URL,
        model: String,
        timeout: TimeInterval,
        apiKey: String?
    ) async throws -> RefineOutcome {
        do {
            return try await sendOllamaChatRequest(
                selectedText: selectedText,
                style: style,
                baseURL: baseURL,
                model: model,
                timeout: timeout,
                apiKey: apiKey,
                disableThinking: true
            )
        } catch let RefineError.httpError(statusCode, message)
            where statusCode == 400 && message.lowercased().contains("think") {
            return try await sendOllamaChatRequest(
                selectedText: selectedText,
                style: style,
                baseURL: baseURL,
                model: model,
                timeout: timeout,
                apiKey: apiKey,
                disableThinking: false
            )
        }
    }

    private func sendOllamaChatRequest(
        selectedText: String,
        style: RefineStyle,
        baseURL: URL,
        model: String,
        timeout: TimeInterval,
        apiKey: String?,
        disableThinking: Bool
    ) async throws -> RefineOutcome {
        let chatURL = ollamaURL(base: baseURL, path: "/api/chat")
        var bodyObj: [String: Any] = [
            "model": model,
            "stream": false,
            "format": RefinePromptBuilder.ollamaFormatSchema,
            "options": [
                "temperature": 0.1
            ],
            "messages": [
                ["role": "system", "content": RefinePromptBuilder.systemPrompt(for: style)],
                ["role": "user", "content": RefinePromptBuilder.userPrompt(for: selectedText)]
            ]
        ]
        if disableThinking {
            bodyObj["think"] = false
        }

        var request = URLRequest(url: chatURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuthHeader(to: &request, apiKey: apiKey)
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await transport.send(request, timeout: timeout)
        try validateHTTPStatus(response: response, data: data)

        struct OllamaChatResponse: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let response: String?
        }

        guard let decoded = try? JSONDecoder().decode(OllamaChatResponse.self, from: data) else {
            throw RefineError.invalidResponse("Failed to decode Ollama response.")
        }
        let content = decoded.message?.content ?? decoded.response ?? ""
        return try RefineResponseParser.parse(rawContent: content, originalText: selectedText)
    }

    // MARK: - OpenAI-Compatible

    private func openAIURL(base: URL, endpoint: String) -> URL {
        let raw = base.absoluteString
        if raw.hasSuffix("/chat/completions") && endpoint == "chat/completions" {
            return base
        }
        if raw.hasSuffix("/chat/completions") && endpoint == "models" {
            let trimmed = String(raw.dropLast("/chat/completions".count))
            return URL(string: trimmed + "/models") ?? base
        }
        if raw.hasSuffix("/v1")
            || raw.hasSuffix("/openai")
            || raw.hasSuffix("/v1beta")
            || raw.hasSuffix("/v1alpha") {
            return URL(string: raw + "/" + endpoint) ?? base
        }
        return URL(string: raw + "/v1/" + endpoint) ?? base
    }

    private static let excludedNonChatKeywords: [String] = [
        "embedding", "whisper", "tts", "dall-e", "moderation",
        "realtime", "transcribe", "sora", "omni-moderation", "babbage", "davinci",
        "imagen", "veo", "lyria", "aqa"
    ]

    private func listOpenAIModels(
        baseURL: URL,
        timeout: TimeInterval,
        apiKey: String?
    ) async throws -> [DiscoveredModel] {
        let modelsURL = openAIURL(base: baseURL, endpoint: "models")
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        applyAuthHeader(to: &request, apiKey: apiKey)

        let (data, response) = try await transport.send(request, timeout: timeout)
        try validateHTTPStatus(response: response, data: data)

        struct OpenAIModelsResponse: Decodable {
            struct Item: Decodable { let id: String }
            let data: [Item]?
        }

        guard let decoded = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) else {
            throw RefineError.invalidResponse("Server did not return a standard /models JSON list.")
        }

        let ids = (decoded.data ?? []).map { item -> String in
            if item.id.hasPrefix("models/") {
                return String(item.id.dropFirst("models/".count))
            }
            return item.id
        }
        let filtered = ids.filter { id in
            let lower = id.lowercased()
            return !Self.excludedNonChatKeywords.contains { lower.contains($0) }
        }
        let uniqueSorted = Array(Set(filtered)).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        return uniqueSorted.map { DiscoveredModel(id: $0) }
    }

    private func testOpenAIConnection(
        baseURL: URL,
        model: String,
        locality: EndpointLocality,
        timeout: TimeInterval,
        apiKey: String?,
        startedAt: Date
    ) async throws -> ConnectionTestResult {
        let modelsURL = openAIURL(base: baseURL, endpoint: "models")
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        applyAuthHeader(to: &request, apiKey: apiKey)

        let (data, response) = try await transport.send(request, timeout: timeout)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw RefineError.unauthorized(response.statusCode)
        }
        if (200...299).contains(response.statusCode) {
            let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
            return ConnectionTestResult(
                endpointDescription: EndpointTrust.normalizedOrigin(for: baseURL) ?? baseURL.absoluteString,
                modelName: model,
                locality: locality,
                detail: "Connected to API (\(model)) • \(elapsedMs) ms.",
                latencyMilliseconds: elapsedMs
            )
        }

        // Some OpenAI-compatible gateways do not implement GET /models; fall back to a minimal chat probe.
        if response.statusCode == 404 || response.statusCode == 405 {
            let chatURL = openAIURL(base: baseURL, endpoint: "chat/completions")
            var probe = URLRequest(url: chatURL)
            probe.httpMethod = "POST"
            probe.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyAuthHeader(to: &probe, apiKey: apiKey)
            let body: [String: Any] = [
                "model": model,
                "max_tokens": 8,
                "temperature": 0,
                "messages": [
                    ["role": "user", "content": "Reply with OK."]
                ]
            ]
            probe.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (probeData, probeResponse) = try await transport.send(probe, timeout: timeout)
            try validateHTTPStatus(response: probeResponse, data: probeData)
            let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
            return ConnectionTestResult(
                endpointDescription: EndpointTrust.normalizedOrigin(for: baseURL) ?? baseURL.absoluteString,
                modelName: model,
                locality: locality,
                detail: "Connected to API (\(model)) • \(elapsedMs) ms.",
                latencyMilliseconds: elapsedMs
            )
        }

        try validateHTTPStatus(response: response, data: data)
        let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
        return ConnectionTestResult(
            endpointDescription: EndpointTrust.normalizedOrigin(for: baseURL) ?? baseURL.absoluteString,
            modelName: model,
            locality: locality,
            detail: "Connected • \(elapsedMs) ms.",
            latencyMilliseconds: elapsedMs
        )
    }

    private func refineViaOpenAI(
        selectedText: String,
        style: RefineStyle,
        baseURL: URL,
        model: String,
        timeout: TimeInterval,
        apiKey: String?
    ) async throws -> RefineOutcome {
        do {
            return try await sendOpenAIChatRequest(
                selectedText: selectedText,
                style: style,
                baseURL: baseURL,
                model: model,
                timeout: timeout,
                apiKey: apiKey,
                includeJSONResponseFormat: true
            )
        } catch let RefineError.httpError(statusCode, message)
            where statusCode == 400 && message.lowercased().contains("response_format") {
            return try await sendOpenAIChatRequest(
                selectedText: selectedText,
                style: style,
                baseURL: baseURL,
                model: model,
                timeout: timeout,
                apiKey: apiKey,
                includeJSONResponseFormat: false
            )
        }
    }

    private func sendOpenAIChatRequest(
        selectedText: String,
        style: RefineStyle,
        baseURL: URL,
        model: String,
        timeout: TimeInterval,
        apiKey: String?,
        includeJSONResponseFormat: Bool
    ) async throws -> RefineOutcome {
        let chatURL = openAIURL(base: baseURL, endpoint: "chat/completions")
        var bodyObj: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": RefinePromptBuilder.systemPrompt(for: style)],
                ["role": "user", "content": RefinePromptBuilder.userPrompt(for: selectedText)]
            ]
        ]
        if includeJSONResponseFormat {
            bodyObj["response_format"] = ["type": "json_object"]
        }

        var request = URLRequest(url: chatURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuthHeader(to: &request, apiKey: apiKey)
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await transport.send(request, timeout: timeout)
        try validateHTTPStatus(response: response, data: data)

        struct OpenAIChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                }
                let message: Message?
            }
            let choices: [Choice]?
        }

        guard let decoded = try? JSONDecoder().decode(OpenAIChatResponse.self, from: data) else {
            throw RefineError.invalidResponse("Failed to decode OpenAI-compatible response.")
        }
        let content = decoded.choices?.first?.message?.content ?? ""
        return try RefineResponseParser.parse(rawContent: content, originalText: selectedText)
    }

    // MARK: - Helpers

    private func applyAuthHeader(to request: inout URLRequest, apiKey: String?) {
        guard let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return
        }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    }

    private func validateHTTPStatus(response: HTTPURLResponse, data: Data) throws {
        if response.statusCode == 401 || response.statusCode == 403 {
            throw RefineError.unauthorized(response.statusCode)
        }
        guard (200...299).contains(response.statusCode) else {
            let serverMsg = extractErrorMessage(from: data)
            throw RefineError.httpError(statusCode: response.statusCode, message: serverMsg)
        }
    }

    private func extractErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            struct InnerError: Decodable { let message: String? }
            let error: InnerError?
            let message: String?
        }
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            if let m = envelope.error?.message, !m.isEmpty { return m }
            if let m = envelope.message, !m.isEmpty { return m }
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return String(raw.prefix(160))
        }
        return ""
    }

    private static func formatByteSize(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_000_000.0
        return String(format: "%.0f MB", max(1, mb))
    }
}
