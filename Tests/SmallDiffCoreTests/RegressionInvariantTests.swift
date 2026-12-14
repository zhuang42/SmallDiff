import Foundation
import XCTest
@testable import SmallDiffCore

private final class InvariantStubClient: RefineServiceClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _styles: [RefineStyle] = []
    var handler: ((String, RefineStyle) async throws -> RefineOutcome)?

    var recordedStyles: [RefineStyle] {
        lock.lock()
        defer { lock.unlock() }
        return _styles
    }

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await refine(selectedText: selectedText, style: config.defaultStyle, config: config, apiKey: apiKey)
    }

    private func recordStyle(_ style: RefineStyle) {
        lock.lock()
        _styles.append(style)
        lock.unlock()
    }

    func refine(
        selectedText: String,
        style: RefineStyle,
        config: ServiceConfig,
        apiKey: String?
    ) async throws -> RefineOutcome {
        recordStyle(style)
        if let handler {
            return try await handler(selectedText, style)
        }
        return .looksGood
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(
            endpointDescription: config.displayDestination,
            modelName: config.modelName,
            locality: .loopback,
            detail: "OK"
        )
    }
}

/// Automated regression tests mapped 1:1 to `docs/specs/INVARIANTS.md`.
/// Any failure here indicates a user-visible contract regression and must block release.
@MainActor
final class RegressionInvariantTests: XCTestCase {

    /// INV-01: Every `.refined` preview (Refine, Minimal, Native, Proactive, Voice Edit) MUST open with
    /// inline word diff visible by default (`showDiff == true`). Toggling Clean/Diff (`D`) MUST persist
    /// across `Minimal <-> Native` switches within a session and reset to `true` on the next session.
    func testINV01_InlineWordDiffVisibleByDefaultAndPreservedAcrossStyleSwitches() async throws {
        let client = InvariantStubClient()
        client.handler = { text, style in
            let revised = (style == .minimal) ? "I love you" : "I really love you"
            return .refined(
                original: text,
                revised: revised,
                segments: WordDiffEngine.diff(original: text, revised: revised)
            )
        }
        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: .macOSDefault,
            client: client
        )
        let controller = RefineSessionController(client: client, configManager: configManager)
        let anchor = SelectionAnchor(sourceID: "editor-1", selectedText: "i loves you")

        // 1. Fresh Refine request opens with inline word diff visible by default (`showDiff == true`).
        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false, style: .minimal))
        try await Task.sleep(nanoseconds: 40_000_000)

        guard case .preview(_, .refined(let orig, let rev, let segs), let initialShowDiff, false) = controller.state else {
            return XCTFail("Expected .preview(.refined), got \(controller.state)")
        }
        XCTAssertEqual(orig, "i loves you")
        XCTAssertEqual(rev, "I love you")
        XCTAssertTrue(initialShowDiff, "INV-01 VIOLATION: Preview MUST open with inline word diff enabled by default")
        XCTAssertTrue(segs.contains { $0.operation == .delete && $0.text == "i" })
        XCTAssertTrue(segs.contains { $0.operation == .insert && $0.text == "I" })
        XCTAssertTrue(segs.contains { $0.operation == .delete && $0.text == "loves" })
        XCTAssertTrue(segs.contains { $0.operation == .insert && $0.text == "love" })

        // 2. Switching Minimal -> Native MUST preserve `showDiff == true` (never wipe diff back to false).
        XCTAssertTrue(controller.switchStyle(.native, currentAnchor: anchor))
        try await Task.sleep(nanoseconds: 40_000_000)
        guard case .preview(_, .refined(_, let nativeRev, _), let afterSwitchShowDiff, false) = controller.state else {
            return XCTFail("Expected Native preview, got \(controller.state)")
        }
        XCTAssertEqual(nativeRev, "I really love you")
        XCTAssertTrue(afterSwitchShowDiff, "INV-01 VIOLATION: Switching Minimal <-> Native must preserve showDiff == true")

        // 3. Toggling to Clean (`D`) flips to `false` and persists across style switch within the same session.
        controller.toggleDiff()
        if case .preview(_, _, let cleanFlag, false) = controller.state {
            XCTAssertFalse(cleanFlag)
        } else {
            XCTFail("Expected preview after toggleDiff")
        }

        XCTAssertTrue(controller.switchStyle(.minimal, currentAnchor: anchor))
        try await Task.sleep(nanoseconds: 40_000_000)
        if case .preview(_, _, let preservedCleanFlag, false) = controller.state {
            XCTAssertFalse(preservedCleanFlag, "Explicit Clean toggle should persist across style switch within same session")
        } else {
            XCTFail("Expected Minimal preview after switch")
        }

        // 4. Dismissing and starting a new session restores default `showDiff == true`.
        controller.dismiss()
        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false, style: .minimal))
        try await Task.sleep(nanoseconds: 40_000_000)
        if case .preview(_, _, let resetShowDiff, false) = controller.state {
            XCTAssertTrue(resetShowDiff, "INV-01 VIOLATION: New session must default back to showDiff == true")
        } else {
            XCTFail("Expected new preview with showDiff == true")
        }

        // 5. Proactive promotion and Single-Pass Voice Edit (`presentPrecomputed`) MUST open with `showDiff == true`.
        let voiceEdited = "I love you!"
        let precomputed: RefineOutcome = .refined(
            original: "i loves you",
            revised: voiceEdited,
            segments: WordDiffEngine.diff(original: "i loves you", revised: voiceEdited)
        )
        XCTAssertTrue(controller.presentPrecomputed(anchor: anchor, outcome: precomputed, style: .minimal, isSecureField: false))
        guard case .preview(_, _, let precomputedShowDiff, false) = controller.state else {
            return XCTFail("Expected precomputed preview, got \(controller.state)")
        }
        XCTAssertTrue(precomputedShowDiff, "INV-01 VIOLATION: presentPrecomputed (Voice Edit / Proactive) must open with showDiff == true")
    }

    /// INV-09: Lossless word diff round-trip holds on capitalization, inflection, code identifiers, URLs, and newlines.
    func testINV09_WordDiffLosslessRoundTripInvariant() {
        let pairs: [(String, String)] = [
            ("i loves you", "I love you"),
            ("I’ll probally miss standup today.", "I’ll probably miss standup today."),
            ("Can you explain me why retry_count is 3?", "Can you explain to me why retry_count is 3?"),
            ("Check https://example.com/docs\nwe definately need retry_count=3", "Check https://example.com/docs\nWe definitely need retry_count=3")
        ]

        for (original, revised) in pairs {
            let segments = WordDiffEngine.diff(original: original, revised: revised)
            let reconstructedOriginal = segments.filter { $0.operation != .insert }.map(\.text).joined()
            let reconstructedRevised = segments.filter { $0.operation != .delete }.map(\.text).joined()
            XCTAssertEqual(reconstructedOriginal, original)
            XCTAssertEqual(reconstructedRevised, revised)
            XCTAssertTrue(segments.contains { $0.operation != .equal })
        }
    }

    /// INV-07: Cross-vendor keys must NEVER leak between Google Gemini and OpenAI endpoints,
    /// including when upgrading from an older OpenAI key to a Google Gemini key.
    func testINV07_CrossVendorAPIKeysNeverLeak() throws {
        // Case A: OpenAI-only key in Models never leaks to Gemini Voice.
        let openAIOnlySecrets = InMemorySecretStore()
        try openAIOnlySecrets.saveSecret("sk-openai-only-secret", forAccount: SmallDiffStorageKeys.apiKeyAccount)
        let voiceManager = VoiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: openAIOnlySecrets,
            defaultConfig: .macOSDefault
        )
        XCTAssertEqual(voiceManager.activeConfig.engine, .geminiLive)
        XCTAssertNil(
            voiceManager.effectiveAPIKey(),
            "INV-07 VIOLATION: OpenAI key must never be sent to Google Gemini Voice"
        )

        // Case B: Gemini-only key in Voice never leaks to OpenAI Models, and seamlessly powers Gemini Models.
        let geminiOnlySecrets = InMemorySecretStore()
        try geminiOnlySecrets.saveSecret("AIza-gemini-only-secret", forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)
        let geminiOnlyModelManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: geminiOnlySecrets,
            defaultConfig: ServicePreset.openAI.config
        )
        XCTAssertNil(
            geminiOnlyModelManager.effectiveAPIKey(for: ServicePreset.openAI.config),
            "INV-07 VIOLATION: Google Gemini key must never be sent to OpenAI Models"
        )
        XCTAssertEqual(
            geminiOnlyModelManager.effectiveAPIKey(for: ServicePreset.googleGemini.config),
            "AIza-gemini-only-secret",
            "INV-07: Same-vendor Google Gemini key must seamlessly share across Voice and Models"
        )

        // Case C: Mixed upgrade (stale OpenAI key in Models + new Gemini key in Voice) routes each key strictly to its own vendor!
        let mixedSecrets = InMemorySecretStore()
        try mixedSecrets.saveSecret("sk-openai-legacy-key", forAccount: SmallDiffStorageKeys.apiKeyAccount)
        try mixedSecrets.saveSecret("AIza-gemini-new-key", forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)
        let mixedModelManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: mixedSecrets,
            defaultConfig: ServicePreset.googleGemini.config
        )
        XCTAssertEqual(
            mixedModelManager.effectiveAPIKey(for: ServicePreset.googleGemini.config),
            "AIza-gemini-new-key",
            "INV-07 VIOLATION: Stale OpenAI key must never shadow Gemini Voice key for Google Gemini endpoint"
        )
        XCTAssertEqual(
            mixedModelManager.effectiveAPIKey(for: ServicePreset.openAI.config),
            "sk-openai-legacy-key"
        )
    }

    /// INV-08: Bitter Lesson / pure model contract — `RefineResponseParser` faithfully honors the model's
    /// exact decision (`looksGood` vs `revisedText`) without heuristic grammar/spellcheck post-rewrites.
    func testINV08_PureModelOutputHonoredWithoutHeuristicOverrides() throws {
        let unchanged = try RefineResponseParser.parse(
            rawContent: "{\"status\":\"looks_good\",\"text\":\"i loves you\"}",
            originalText: "i loves you"
        )
        XCTAssertEqual(unchanged, .looksGood)

        let fixed = try RefineResponseParser.parse(
            rawContent: "{\"status\":\"refined\",\"text\":\"I love you\"}",
            originalText: "i loves you"
        )
        if case .refined(let orig, let rev, let segs) = fixed {
            XCTAssertEqual(orig, "i loves you")
            XCTAssertEqual(rev, "I love you")
            XCTAssertFalse(segs.isEmpty)
        } else {
            XCTFail("Expected .refined outcome, got \(fixed)")
        }
    }
}
