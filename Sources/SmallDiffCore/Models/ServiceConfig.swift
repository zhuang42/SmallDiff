import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Sendable, Equatable {
    case ollama
    case openAICompatible

    public var displayName: String {
        switch self {
        case .ollama:
            return "Ollama"
        case .openAICompatible:
            return "OpenAI-Compatible API"
        }
    }
}

public struct ServiceConfig: Codable, Equatable, Sendable {
    public var provider: ProviderKind
    public var baseURLString: String
    public var modelName: String
    public var timeoutSeconds: TimeInterval

    public init(
        provider: ProviderKind,
        baseURLString: String,
        modelName: String,
        timeoutSeconds: TimeInterval = 15
    ) {
        self.provider = provider
        self.baseURLString = baseURLString
        self.modelName = modelName
        self.timeoutSeconds = timeoutSeconds
    }

    public static let macOSDefault = ServiceConfig(
        provider: .ollama,
        baseURLString: "http://127.0.0.1:11434",
        modelName: "llama3.2",
        timeoutSeconds: 15
    )

    public static let iOSDefault = ServiceConfig(
        provider: .openAICompatible,
        baseURLString: "https://api.openai.com/v1",
        modelName: "gpt-4o-mini",
        timeoutSeconds: 15
    )

    public var normalizedBaseURL: URL? {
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
        if let origin = originKey {
            return origin
        }
        return baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func validatedURL() throws -> URL {
        guard let url = normalizedBaseURL else {
            throw RefineError.invalidConfiguration("Enter a valid http:// or https:// server URL.")
        }
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw RefineError.invalidConfiguration("Enter a model name.")
        }
        return url
    }
}

public struct ConnectionTestResult: Equatable, Sendable {
    public let endpointDescription: String
    public let modelName: String
    public let locality: EndpointLocality
    public let detail: String

    public init(
        endpointDescription: String,
        modelName: String,
        locality: EndpointLocality,
        detail: String
    ) {
        self.endpointDescription = endpointDescription
        self.modelName = modelName
        self.locality = locality
        self.detail = detail
    }
}
