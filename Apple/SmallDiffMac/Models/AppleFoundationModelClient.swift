import AppKit
import Foundation
import SmallDiffCore

#if canImport(FoundationModels)
import FoundationModels

/// Single-field `@Generable` output eliminates the premature `looksGood: Bool` field-order bias
/// where 3B on-device models emit `looksGood=true` before proofreading token-by-token.
/// Pure model output — zero regex or spellchecker overrides.
@available(macOS 26.0, *)
@Generable
struct AppleOnDeviceRefinePayload {
    @Guide(description: "Complete proofread English text with all grammar, spelling, capitalization, and agreement errors fixed. Copy the input verbatim only when it has zero errors.")
    var revisedText: String
}

@available(macOS 26.0, *)
private enum AppleFoundationModelEngine {
    static func instructions(for style: RefineStyle) -> String {
        RefinePromptBuilder.appleOnDeviceInstructions(for: style)
    }

    static func availabilityStatus() -> AppleOnDeviceAvailability {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return .ready
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .deviceNotEligible
            case .appleIntelligenceNotEnabled:
                return .appleIntelligenceNotEnabled
            case .modelNotReady:
                return .modelNotReady
            @unknown default:
                return .unavailable("Apple Intelligence on-device model is currently unavailable.")
            }
        }
    }

    static func availabilityError(for model: SystemLanguageModel) -> RefineError? {
        switch model.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .invalidConfiguration("Apple Intelligence requires an Apple Silicon Mac (M1 or later).")
            case .appleIntelligenceNotEnabled:
                return .invalidConfiguration("Turn on Apple Intelligence in System Settings to use the on-device model.")
            case .modelNotReady:
                return .invalidConfiguration("Apple's on-device language model is still downloading or preparing. Try again shortly.")
            @unknown default:
                return .invalidConfiguration("Apple Intelligence on-device model is currently unavailable.")
            }
        }
    }

    static func prewarm(style: RefineStyle = .minimal) {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard case .available = model.availability else { return }
        let session = LanguageModelSession(model: model, instructions: instructions(for: style))
        session.prewarm()
    }

    static func testAvailability() throws -> ConnectionTestResult {
        let startedAt = Date()
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        if let error = availabilityError(for: model) {
            throw error
        }
        let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
        return ConnectionTestResult(
            endpointDescription: "On-Device (Apple Intelligence)",
            modelName: "Apple System Language Model",
            locality: .loopback,
            detail: "Apple Intelligence on-device model is ready • \(elapsedMs) ms.",
            latencyMilliseconds: elapsedMs
        )
    }

    static func refine(selectedText: String, style: RefineStyle) async throws -> RefineOutcome {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        if let error = availabilityError(for: model) {
            throw error
        }
        let session = LanguageModelSession(model: model, instructions: instructions(for: style))
        let options = GenerationOptions(sampling: .greedy)
        do {
            let response = try await session.respond(
                to: RefinePromptBuilder.userPrompt(for: selectedText),
                generating: AppleOnDeviceRefinePayload.self,
                options: options
            )
            return try RefineResponseParser.buildOutcome(
                looksGood: false,
                revisedText: response.content.revisedText,
                originalText: selectedText
            )
        } catch is CancellationError {
            throw RefineError.cancelled
        } catch let error as RefineError {
            throw error
        } catch let generationError as LanguageModelSession.GenerationError {
            throw mapGenerationError(generationError)
        } catch {
            throw RefineError.invalidResponse("On-device model could not refine this text: \(error.localizedDescription)")
        }
    }

    private static func mapGenerationError(_ error: LanguageModelSession.GenerationError) -> RefineError {
        switch error {
        case .exceededContextWindowSize:
            return .invalidResponse("Selected text is too long for Apple's on-device model. Select a shorter paragraph or switch to Local Ollama.")
        case .guardrailViolation, .refusal:
            return .invalidResponse("Apple's on-device safety filter declined this passage. You can switch to Local Ollama in Settings.")
        case .assetsUnavailable:
            return .invalidConfiguration("Apple's on-device model assets are not ready yet. Check Apple Intelligence in System Settings.")
        case .unsupportedLanguageOrLocale:
            return .invalidResponse("Apple's on-device model does not support the current locale. Select English text or switch to Local Ollama.")
        case .rateLimited, .concurrentRequests:
            return .networkUnavailable("Apple's on-device model is busy. Please retry in a moment.")
        case .decodingFailure, .unsupportedGuide:
            return .invalidResponse("Apple's on-device model returned an unreadable response. Please retry.")
        @unknown default:
            return .invalidResponse("On-device model error: \(error.localizedDescription)")
        }
    }
}
#endif

enum AppleOnDeviceAvailability: Equatable {
    case ready
    case requiresMacOS26
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unavailable(String)

    var isReady: Bool {
        self == .ready
    }

    var badgeText: String {
        switch self {
        case .ready: return "Ready On-Device"
        case .requiresMacOS26: return "Requires macOS 26+"
        case .deviceNotEligible: return "Apple Silicon Required"
        case .appleIntelligenceNotEnabled: return "Turn On in Settings"
        case .modelNotReady: return "Downloading Model…"
        case .unavailable: return "Unavailable"
        }
    }

    var detailMessage: String {
        switch self {
        case .ready:
            return "Runs 100% locally via Apple FoundationModels. Zero network traffic, no API key, instant startup."
        case .requiresMacOS26:
            return "Apple's built-in FoundationModels API requires macOS 26 or later. Use Local Ollama for on-device inference on macOS 14–15."
        case .deviceNotEligible:
            return "Apple Intelligence requires an Apple Silicon Mac (M1 or later)."
        case .appleIntelligenceNotEnabled:
            return "Enable Apple Intelligence in System Settings → Apple Intelligence & Siri to use Apple's on-device model."
        case .modelNotReady:
            return "macOS is still downloading Apple's on-device language model assets. You can use Local Ollama in the meantime."
        case .unavailable(let message):
            return message
        }
    }

    var canOpenAppleIntelligenceSettings: Bool {
        self == .appleIntelligenceNotEnabled || self == .modelNotReady
    }
}

/// macOS client routing `.appleOnDevice` to Apple's macOS 26+ `FoundationModels` framework
/// while routing `.ollama` and `.openAICompatible` to `LLMClient`.
final class MacHybridRefineClient: RefineServiceClient, Sendable {
    private let networkClient: LLMClient

    init(networkClient: LLMClient = LLMClient()) {
        self.networkClient = networkClient
    }

    static var isAppleOnDeviceSupportedOnCurrentOS: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    static var appleOnDeviceAvailability: AppleOnDeviceAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return AppleFoundationModelEngine.availabilityStatus()
        }
        #endif
        return .requiresMacOS26
    }

    static var isAppleOnDeviceAvailableNow: Bool {
        appleOnDeviceAvailability.isReady
    }

    /// Resolves the best zero-config on-device default for a fresh Mac installation:
    /// prefers Apple Intelligence when ready on macOS 26+, otherwise defaults to Local Ollama (`gemma4:e4b`).
    static func preferredOnDeviceDefaultConfig() -> ServiceConfig {
        isAppleOnDeviceAvailableNow ? .appleOnDeviceDefault : .macOSDefault
    }

    static func prewarmIfAvailable(style: RefineStyle = .minimal) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            Task.detached(priority: .utility) {
                AppleFoundationModelEngine.prewarm(style: style)
            }
        }
        #endif
    }

    @MainActor
    static func openAppleIntelligenceSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Siri-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.siri"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await refine(selectedText: selectedText, style: config.defaultStyle, config: config, apiKey: apiKey)
    }

    func refine(
        selectedText: String,
        style: RefineStyle,
        config: ServiceConfig,
        apiKey: String?
    ) async throws -> RefineOutcome {
        guard config.provider == .appleOnDevice else {
            return try await networkClient.refine(selectedText: selectedText, style: style, config: config, apiKey: apiKey)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await AppleFoundationModelEngine.refine(selectedText: selectedText, style: style)
        }
        #endif
        throw RefineError.invalidConfiguration("Apple Intelligence on-device model requires macOS 26 or later.")
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        guard config.provider == .appleOnDevice else {
            return try await networkClient.testConnection(config: config, apiKey: apiKey)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try AppleFoundationModelEngine.testAvailability()
        }
        #endif
        throw RefineError.invalidConfiguration("Apple Intelligence on-device model requires macOS 26 or later.")
    }

    func listModels(config: ServiceConfig, apiKey: String?) async throws -> [DiscoveredModel] {
        try await networkClient.listModels(config: config, apiKey: apiKey)
    }
}
