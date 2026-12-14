import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Sendable, Equatable {
    case ollama
    case openAICompatible
    case appleOnDevice

    public static let networkProviders: [ProviderKind] = [.ollama, .openAICompatible]

    public var displayName: String {
        switch self {
        case .ollama:
            return "Ollama"
        case .openAICompatible:
            return "OpenAI-Compatible API"
        case .appleOnDevice:
            return "Apple Intelligence (On-Device)"
        }
    }

    public var requiresNetworkEndpoint: Bool {
        self != .appleOnDevice
    }
}

public struct DiscoveredModel: Equatable, Identifiable, Sendable {
    public let id: String
    public let detail: String?

    public init(id: String, detail: String? = nil) {
        self.id = id
        self.detail = detail
    }

    public var displayLabel: String {
        if let detail, !detail.isEmpty {
            return "\(id) (\(detail))"
        }
        return id
    }
}

public enum ServicePreset: String, CaseIterable, Identifiable, Sendable {
    case googleGemini
    case localOllama
    case lanOllama
    case openAI
    case openRouter
    case lmStudio
    case appleOnDevice

    public var id: String { rawValue }

    public static let macPresets: [ServicePreset] = [
        .appleOnDevice, .googleGemini, .localOllama, .openAI, .openRouter, .lmStudio
    ]

    public static let iOSPresets: [ServicePreset] = [
        .googleGemini, .openAI, .lanOllama, .openRouter
    ]

    public var displayName: String {
        switch self {
        case .googleGemini: return "Google Gemini (3.8 Flash)"
        case .localOllama: return "Local Ollama (Mac)"
        case .lanOllama: return "Mac Ollama (LAN)"
        case .openAI: return "OpenAI"
        case .openRouter: return "OpenRouter"
        case .lmStudio: return "LM Studio (Local)"
        case .appleOnDevice: return "Apple Intelligence (On-Device)"
        }
    }

    public var config: ServiceConfig {
        switch self {
        case .googleGemini:
            return .googleGeminiDefault
        case .localOllama:
            return ServiceConfig(provider: .ollama, baseURLString: "http://127.0.0.1:11434", modelName: "gemma4:e4b")
        case .lanOllama:
            return ServiceConfig(provider: .ollama, baseURLString: "http://192.168.1.10:11434", modelName: "gemma4:e4b")
        case .openAI:
            return ServiceConfig(provider: .openAICompatible, baseURLString: "https://api.openai.com/v1", modelName: "gpt-6-luna")
        case .openRouter:
            return ServiceConfig(provider: .openAICompatible, baseURLString: "https://openrouter.ai/api/v1", modelName: "openai/gpt-6-luna")
        case .lmStudio:
            return ServiceConfig(provider: .openAICompatible, baseURLString: "http://127.0.0.1:1234/v1", modelName: "local-model")
        case .appleOnDevice:
            return .appleOnDeviceDefault
        }
    }
}

public struct ServiceConfig: Codable, Equatable, Sendable {
    public var provider: ProviderKind
    public var baseURLString: String
    public var modelName: String
    public var timeoutSeconds: TimeInterval
    public var defaultStyle: RefineStyle
    public var proactiveEnabled: Bool

    public init(
        provider: ProviderKind,
        baseURLString: String,
        modelName: String,
        timeoutSeconds: TimeInterval = 15,
        defaultStyle: RefineStyle = .minimal,
        proactiveEnabled: Bool = false
    ) {
        self.provider = provider
        self.baseURLString = baseURLString
        self.modelName = modelName
        self.timeoutSeconds = timeoutSeconds
        self.defaultStyle = defaultStyle
        self.proactiveEnabled = proactiveEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case baseURLString
        case modelName
        case timeoutSeconds
        case defaultStyle
        case proactiveEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try container.decode(ProviderKind.self, forKey: .provider)
        self.baseURLString = try container.decode(String.self, forKey: .baseURLString)
        self.modelName = try container.decode(String.self, forKey: .modelName)
        self.timeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? 15
        self.defaultStyle = try container.decodeIfPresent(RefineStyle.self, forKey: .defaultStyle) ?? .minimal
        self.proactiveEnabled = try container.decodeIfPresent(Bool.self, forKey: .proactiveEnabled) ?? false
    }

    /// Proactive background analysis is strictly restricted to on-device / loopback endpoints
    /// so user typing is never silently streamed to remote cloud services.
    public var supportsOnDeviceProactive: Bool {
        if !provider.requiresNetworkEndpoint {
            return true
        }
        guard let url = normalizedBaseURL else { return false }
        return EndpointTrust.classify(url: url) == .loopback
    }

    public var isGoogleGeminiEndpoint: Bool {
        guard provider == .openAICompatible, let host = normalizedBaseURL?.host?.lowercased() else {
            return false
        }
        return host.contains("googleapis.com")
    }

    public static let appleOnDeviceDefault = ServiceConfig(
        provider: .appleOnDevice,
        baseURLString: "apple://on-device",
        modelName: "Apple System Language Model",
        timeoutSeconds: 15,
        defaultStyle: .minimal,
        proactiveEnabled: false
    )

    public static let googleGeminiDefault = ServiceConfig(
        provider: .openAICompatible,
        baseURLString: "https://generativelanguage.googleapis.com/v1beta/openai",
        modelName: "gemini-3.8-flash",
        timeoutSeconds: 15,
        defaultStyle: .minimal,
        proactiveEnabled: false
    )

    public static let macOSDefault = ServiceConfig(
        provider: .ollama,
        baseURLString: "http://127.0.0.1:11434",
        modelName: "gemma4:e4b",
        timeoutSeconds: 15,
        defaultStyle: .minimal,
        proactiveEnabled: false
    )

    public static let iOSDefault = ServiceConfig(
        provider: .openAICompatible,
        baseURLString: "https://generativelanguage.googleapis.com/v1beta/openai",
        modelName: "gemini-3.8-flash",
        timeoutSeconds: 15
    )

    public var normalizedBaseURL: URL? {
        guard provider.requiresNetworkEndpoint else { return nil }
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
        if provider == .appleOnDevice {
            return "On-Device (Apple Intelligence)"
        }
        if let origin = originKey {
            return origin
        }
        return baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func validatedURL() throws -> URL {
        guard provider.requiresNetworkEndpoint else {
            return URL(string: "http://127.0.0.1")!
        }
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
    public let latencyMilliseconds: Int?

    public init(
        endpointDescription: String,
        modelName: String,
        locality: EndpointLocality,
        detail: String,
        latencyMilliseconds: Int? = nil
    ) {
        self.endpointDescription = endpointDescription
        self.modelName = modelName
        self.locality = locality
        self.detail = detail
        self.latencyMilliseconds = latencyMilliseconds
    }
}
