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

    /// INV-15: Single-key Push-to-Talk (`Hold Right ⌥` / `Hold Fn`) never misfires on Left Option,
    /// quick accidental taps, or modifier+key chords, and `ContextTermExtractor` extracts code identifiers
    /// while strictly blocking URLs, emails, and credential tokens from `custom_vocabulary`.
    func testINV15_PushToTalkStateMachineAndPrivacySafeContextExtractor() throws {
        var machine = PushToTalkStateMachine(mode: .holdRightOption, armDelaySeconds: 0.16, minimumActiveSeconds: 0.25)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 1. Left Option (keyCode 58) NEVER arms when Hold Right Option is active.
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.leftOptionKeyCode, modifiers: [.option], now: t0),
            .none
        )

        // 2. Right Option + Shift combo NEVER arms.
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.rightOptionKeyCode, modifiers: [.option, .shift], now: t0),
            .none
        )

        // 3. Quick accidental Right Option tap (< armDelaySeconds) disarms without starting.
        let quickAction = machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.rightOptionKeyCode, modifiers: [.option], now: t0)
        guard case .scheduleArm(let quickToken, _) = quickAction else {
            return XCTFail("Expected .scheduleArm on Right Option press, got \(quickAction)")
        }
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.rightOptionKeyCode, modifiers: [], now: t0.addingTimeInterval(0.05)),
            .cancelArm
        )
        XCTAssertEqual(machine.handleArmTimerFired(token: quickToken, now: t0.addingTimeInterval(0.20)), .none)

        // 4. Right Option + letter chord disarms immediately on keyDown.
        guard case .scheduleArm(let chordToken, _) = machine.handleFlagsChanged(
            keyCode: PushToTalkStateMachine.rightOptionKeyCode,
            modifiers: [.option],
            now: t0.addingTimeInterval(1.0)
        ) else {
            return XCTFail("Expected .scheduleArm before chord test")
        }
        XCTAssertEqual(machine.handleKeyDown(keyCode: 8), .cancelArm) // e.g. Right ⌥ + C
        XCTAssertEqual(machine.handleArmTimerFired(token: chordToken, now: t0.addingTimeInterval(1.2)), .none)

        // 5. Deliberate hold arms -> starts -> releases with tooShort == false after >= 0.25s.
        guard case .scheduleArm(let holdToken, _) = machine.handleFlagsChanged(
            keyCode: PushToTalkStateMachine.rightOptionKeyCode,
            modifiers: [.option],
            now: t0.addingTimeInterval(2.0)
        ) else {
            return XCTFail("Expected .scheduleArm for deliberate hold")
        }
        XCTAssertEqual(machine.handleArmTimerFired(token: holdToken, now: t0.addingTimeInterval(2.16)), .startDictation)
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.rightOptionKeyCode, modifiers: [], now: t0.addingTimeInterval(3.0)),
            .finishDictation(tooShort: false)
        )

        // 6. Very brief active hold (< 0.25s) marks tooShort == true so UI discards silently.
        guard case .scheduleArm(let shortToken, _) = machine.handleFlagsChanged(
            keyCode: PushToTalkStateMachine.rightOptionKeyCode,
            modifiers: [.option],
            now: t0.addingTimeInterval(4.0)
        ) else {
            return XCTFail("Expected .scheduleArm for short hold")
        }
        XCTAssertEqual(machine.handleArmTimerFired(token: shortToken, now: t0.addingTimeInterval(4.16)), .startDictation)
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.rightOptionKeyCode, modifiers: [], now: t0.addingTimeInterval(4.25)),
            .finishDictation(tooShort: true)
        )

        // 7. Hold Fn mode + Esc cancellation while active.
        XCTAssertEqual(machine.setMode(.holdFn), .none)
        guard case .scheduleArm(let fnToken, _) = machine.handleFlagsChanged(
            keyCode: PushToTalkStateMachine.functionKeyCode,
            modifiers: [.function],
            now: t0.addingTimeInterval(5.0)
        ) else {
            return XCTFail("Expected .scheduleArm for Hold Fn")
        }
        XCTAssertEqual(machine.handleArmTimerFired(token: fnToken, now: t0.addingTimeInterval(5.16)), .startDictation)
        XCTAssertEqual(machine.handleKeyDown(keyCode: PushToTalkStateMachine.escapeKeyCode), .cancelDictation)

        // 8. Toggle-only mode ignores modifier holds completely.
        XCTAssertEqual(machine.setMode(.toggleShortcutOnly), .none)
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: PushToTalkStateMachine.rightOptionKeyCode, modifiers: [.option], now: t0.addingTimeInterval(6.0)),
            .none
        )

        // 9. Privacy-safe ContextTermExtractor harvests filenames/identifiers and strictly drops emails, URLs, and secrets.
        let sampleContext = """
        Xcode — GeminiLiveTranscribeClient.swift Info.plist retry_count SmallDiffCore HUD
        Contact alice@example.com or visit https://internal.example.com/secret/deploy_key
        Tokens: AIzaDemo123456 sk-demo12345 ghp_demo12345 0123456789abcdef0123456789abcdef
        """
        let extracted = ContextTermExtractor.extractTerms(from: sampleContext)
        XCTAssertTrue(extracted.contains("GeminiLiveTranscribeClient.swift"))
        XCTAssertTrue(extracted.contains("Info.plist"))
        XCTAssertTrue(extracted.contains("retry_count"))
        XCTAssertTrue(extracted.contains("SmallDiffCore"))
        XCTAssertTrue(extracted.contains("HUD"))
        XCTAssertFalse(extracted.contains(where: { $0.lowercased().contains("alice") || $0.contains("@") }))
        XCTAssertFalse(extracted.contains(where: { $0.lowercased().contains("example.com") || $0.contains("deploy_key") }))
        XCTAssertFalse(extracted.contains(where: { $0.hasPrefix("AIza") || $0.hasPrefix("sk-") || $0.hasPrefix("ghp_") }))
        XCTAssertFalse(extracted.contains("0123456789abcdef0123456789abcdef"))
    }

    /// INV-16: Unified `VoiceDictationSession` protocol supports clean switching between Google Gemini Live 1
    /// and Apple On-Device without brittle hidden cross-engine fallbacks, preserves backwards-compatible decoding,
    /// and exposes the focused 2-engine preset list (`[.geminiLive1, .appleOnDeviceOffline]`).
    func testINV16_UnifiedVoiceDictationSessionZeroHiddenFallbackAndFocusedPresets() async throws {
        // 1. Focused presets contain exactly Google Gemini Live 1 + Apple On-Device.
        XCTAssertEqual(VoiceServicePreset.focusedPresets, [.geminiLive1, .appleOnDeviceOffline])

        // 2. Backwards-compatible VoiceServiceConfig decoding defaults missing `triggerMode` to `.holdRightOption`.
        let legacyJSON = """
        {
          "engine": "geminiLive",
          "baseURLString": "https://generativelanguage.googleapis.com",
          "modelName": "gemini-transcribe-live-1",
          "transcriptionMode": "smart",
          "simplifiedChinesePreferred": true,
          "reuseRefineAPIKey": true,
          "autoShareToKeyboard": false,
          "timeoutSeconds": 25,
          "lexicon": []
        }
        """
        let decoded = try JSONDecoder().decode(VoiceServiceConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.triggerMode, .holdRightOption)

        // 3. PCM16 little-endian codec round-trip is bit-exact.
        let samples: [Int16] = [-32768, -1234, 0, 1234, 32767]
        let encoded = VoicePCM16Codec.encodeLittleEndian(samples)
        XCTAssertEqual(encoded.count, samples.count * 2)
        XCTAssertEqual(VoicePCM16Codec.decodeLittleEndian(encoded), samples)

        // 4. Provider routes `.geminiLive` cleanly and surfaces real errors directly (ZERO hidden batch fallback).
        final class TrackingBatchClient: VoiceTranscriptionClient, @unchecked Sendable {
            private let lock = NSLock()
            private var _transcribeCalls = 0
            var transcribeCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return _transcribeCalls
            }
            private func incrementCalls() {
                lock.lock()
                _transcribeCalls += 1
                lock.unlock()
            }
            func transcribe(
                audioWAVData: Data,
                audioDurationSeconds: Double,
                config: VoiceServiceConfig,
                apiKey: String?,
                sourceText: String?,
                contextTerms: [String]
            ) async throws -> VoiceTranscriptionResult {
                incrementCalls()
                return VoiceTranscriptionResult(text: "should-never-fallback", providerLabel: "Batch", audioDurationSeconds: audioDurationSeconds)
            }
            func testVoiceConnection(config: VoiceServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
                ConnectionTestResult(endpointDescription: config.displayDestination, modelName: config.modelName, locality: .loopback, detail: "OK")
            }
        }

        final class MockAppleSession: VoiceDictationSession, @unchecked Sendable {
            func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
                onEvent(.connected)
                onEvent(.interim("测试"))
            }
            func feedPCM16(_ pcmData: Data) async {}
            func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
                VoiceTranscriptionResult(text: "Apple On-Device OK", providerLabel: "Apple On-Device", audioDurationSeconds: audioDurationSeconds)
            }
            func cancel() async {}
        }

        let batchSpy = TrackingBatchClient()
        let provider = DefaultVoiceDictationProvider(
            cloudClient: batchSpy,
            onDeviceSessionFactory: { _ in MockAppleSession() }
        )

        // Switching to Apple On-Device goes cleanly through the exact same VoiceDictationSession protocol.
        let appleConfig = VoiceServicePreset.appleOnDeviceOffline.config(preserving: .macOSDefault)
        let appleSession = try provider.makeSession(request: VoiceDictationRequest(config: appleConfig, locale: "zh-CN"))
        try await appleSession.start { _ in }
        await appleSession.feedPCM16(encoded)
        let appleResult = try await appleSession.finish(audioDurationSeconds: 1.0)
        XCTAssertEqual(appleResult.text, "Apple On-Device OK")

        // Gemini Live missing key fails transparently without EVER invoking the batch fallback client!
        let liveSession = try provider.makeSession(request: VoiceDictationRequest(config: .macOSDefault, apiKey: nil))
        do {
            try await liveSession.start { _ in }
            XCTFail("Expected missingAPIKey from GeminiLiveDictationSession")
        } catch let error as VoiceError {
            guard case .missingAPIKey = error else {
                return XCTFail("Expected .missingAPIKey, got \(error)")
            }
        }
        XCTAssertEqual(batchSpy.transcribeCalls, 0, "INV-16 VIOLATION: Gemini Live must NEVER silently fall back to batch HTTP")
    }

    /// INV-17: Self-managed local Adaptive Vocabulary ranks smoothly across 20,000+ terms by
    /// live-screen overlap + user corrections + app/topic affinity + frecency for both Google Gemini (1,000)
    /// and Apple Speech (100), learns localized English & Chinese corrections via PostDictationEditLearner,
    /// and strictly enforces SensitiveContextPolicy and secret/URL/email/UUID/filename scrubbing.
    func testINV17_AdaptiveVocabularyContextualRanking20kEditLearnerAndPrivacyFirewall() throws {
        // 1. VoiceServiceConfig enables Adaptive Vocabulary by default on macOS & iOS.
        XCTAssertTrue(VoiceServiceConfig.macOSDefault.adaptiveVocabularyEnabled)
        XCTAssertTrue(VoiceServiceConfig.iOSDefault.adaptiveVocabularyEnabled)

        // 2. ContextTermExtractor merges on-device NLTagger proper nouns + backticks + @handles while blocking secrets/emails/UUIDs/.env.
        let extracted = ContextTermExtractor.extractTerms(
            from: "Review `SpeechAnalyzer` with @lanzhou before emailing bob@example.com or reading .env 550e8400-e29b-41d4-a716-446655440000 AIzaSecret999",
            additionalProperNouns: ["Antigravity", "蓝舟", "Kubernetes", "alice@example.com"]
        )
        XCTAssertTrue(extracted.contains("Antigravity"))
        XCTAssertTrue(extracted.contains("蓝舟"))
        XCTAssertTrue(extracted.contains("Kubernetes"))
        XCTAssertTrue(extracted.contains("SpeechAnalyzer"))
        XCTAssertTrue(extracted.contains("lanzhou"))
        XCTAssertFalse(extracted.contains(where: { $0.contains("@") || $0.lowercased().contains("bob") || $0.lowercased().contains("alice") }))
        XCTAssertFalse(extracted.contains(where: { $0.lowercased().contains(".env") || $0.hasPrefix("AIza") }))
        XCTAssertFalse(extracted.contains("550e8400-e29b-41d4-a716-446655440000"))

        // 3. SensitiveContextPolicy strictly excludes password managers, private browsing, banking titles, and secret files.
        XCTAssertTrue(SensitiveContextPolicy.shouldSkipContextHarvest(bundleID: "com.1password.1password", windowTitle: "Vault"))
        XCTAssertTrue(SensitiveContextPolicy.shouldSkipContextHarvest(bundleID: "com.apple.Passwords", windowTitle: "Passwords"))
        XCTAssertTrue(SensitiveContextPolicy.shouldSkipContextHarvest(bundleID: "com.google.Chrome", windowTitle: "Chase Online Banking — Incognito"))
        XCTAssertFalse(SensitiveContextPolicy.shouldSkipContextHarvest(bundleID: "com.microsoft.VSCode", windowTitle: "AdaptiveVocabulary.swift — SmallDiff"))
        XCTAssertTrue(SensitiveContextPolicy.isSensitiveFilename(".env.local"))
        XCTAssertTrue(SensitiveContextPolicy.isSensitiveFilename("id_ed25519"))
        XCTAssertTrue(SensitiveContextPolicy.isSensitiveFilename("credentials.json"))
        XCTAssertFalse(SensitiveContextPolicy.isSensitiveFilename("AdaptiveVocabulary.swift"))

        // 4. PostDictationEditLearner extracts English spacing/casing fixes and CJK word corrections (simulating NLTokenizer).
        let enFix = PostDictationEditLearner.extractCorrectedTerms(
            insertedText: "Open Say Key on Mac OS right now",
            updatedFieldText: "Open SayKey on macOS right now"
        )
        XCTAssertTrue(enFix.contains("SayKey"))
        XCTAssertTrue(enFix.contains("macOS"))

        let zhFix = PostDictationEditLearner.extractCorrectedTerms(
            insertedText: "明天跟蓝周讨论一下方案",
            updatedFieldText: "明天跟蓝舟讨论一下方案",
            tokenize: { text in
                if text.contains("蓝周") { return ["明天", "跟", "蓝周", "讨论", "一下", "方案"] }
                return ["明天", "跟", "蓝舟", "讨论", "一下", "方案"]
            }
        )
        #if canImport(NaturalLanguage)
        XCTAssertEqual(
            zhFix,
            ["蓝舟"],
            "INV-17 zhFix mismatch: \(AppleNaturalLanguageVocabulary.debugTagSummary(in: "明天跟蓝舟讨论一下方案"))"
        )
        #else
        XCTAssertEqual(zhFix, ["蓝舟"])
        #endif

        // Unrelated full-field rewrite or secret paste learns nothing.
        XCTAssertTrue(PostDictationEditLearner.extractCorrectedTerms(
            insertedText: "Hello team let us meet tomorrow",
            updatedFieldText: "Completely different paragraph pasted from browser"
        ).isEmpty)
        XCTAssertTrue(PostDictationEditLearner.extractCorrectedTerms(
            insertedText: "Use key placeholder",
            updatedFieldText: "Use key AIzaFakeSecretToken123456"
        ).isEmpty)

        // 5. 20,000-entry contextual-frecency ranking test for BOTH Google Gemini (1,000) and Apple Speech (100).
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let storage = InMemoryConfigStorage()
        let store = AdaptiveVocabularyStore(storage: storage, maxStoredEntries: 20_500)

        let bulkTerms = (0..<20_000).map { "GenericTerm\($0)" }
        store.record(
            terms: bulkTerms,
            source: .windowContext,
            appBundleID: "com.apple.Safari",
            topicKeys: ["browsing"],
            now: now.addingTimeInterval(-3 * 86_400)
        )
        store.record(
            terms: ["DictationTranscriber", "SmallDiffCore"],
            source: .userCorrection,
            appBundleID: "com.microsoft.VSCode",
            topicKeys: ["smalldiff"],
            now: now.addingTimeInterval(-3_600)
        )
        store.record(
            terms: ["蓝舟", "温哥华"],
            source: .userCorrection,
            appBundleID: "com.tencent.xinWeChat",
            topicKeys: ["family"],
            now: now.addingTimeInterval(-3_600)
        )
        // Old single-hit ephemeral window term (>14 days old) should be pruned cleanly.
        store.record(
            terms: ["StaleOneOffTerm"],
            source: .windowContext,
            appBundleID: "com.apple.Safari",
            now: now.addingTimeInterval(-20 * 86_400)
        )

        // In VS Code on SmallDiff: code corrections + live screen terms beat WeChat terms and 20k Safari noise!
        let vscodeContext = VocabularyContext(
            appBundleID: "com.microsoft.VSCode",
            topicKeys: ["smalldiff"],
            liveTerms: ["AnalysisContext"]
        )
        let appleTop100 = store.rankTerms(for: vscodeContext, limit: 100, now: now)
        let geminiTop1000 = store.rankTerms(for: vscodeContext, limit: 1_000, now: now)
        XCTAssertEqual(appleTop100.count, 100)
        XCTAssertEqual(geminiTop1000.count, 1_000)
        XCTAssertTrue(appleTop100.prefix(5).contains("DictationTranscriber"))
        XCTAssertTrue(appleTop100.prefix(5).contains("SmallDiffCore"))
        XCTAssertTrue(appleTop100.prefix(10).contains("AnalysisContext"))
        XCTAssertFalse(geminiTop1000.contains("StaleOneOffTerm"))

        // Switch to WeChat: WeChat user corrections outrank VS Code terms inside Apple's tight 100-term budget!
        let wechatContext = VocabularyContext(
            appBundleID: "com.tencent.xinWeChat",
            topicKeys: ["family"],
            liveTerms: []
        )
        let wechatAppleTop100 = store.rankTerms(for: wechatContext, limit: 100, now: now)
        let wechatIdx = wechatAppleTop100.firstIndex(of: "蓝舟") ?? Int.max
        let vscodeIdx = wechatAppleTop100.firstIndex(of: "DictationTranscriber") ?? Int.max
        XCTAssertLessThan(wechatIdx, vscodeIdx, "INV-17: App/topic affinity must prioritize WeChat terms over IDE terms when dictating in WeChat")

        // 6. VoiceConfigManager resolves exact per-engine strategy (1,000 for Gemini; unpadded <=10 high-precision
        //    for Apple On-Device DictationTranscriber to prevent FST dilution) and respects toggle.
        let manager = VoiceConfigManager(storage: storage, secretStore: InMemorySecretStore(), defaultConfig: .macOSDefault)
        XCTAssertEqual(manager.resolvedVocabulary(for: vscodeContext, now: now).count, 1_000)
        try manager.save(config: VoiceServicePreset.appleOnDeviceOffline.config(preserving: .macOSDefault))
        let resolvedApple = manager.resolvedVocabulary(for: vscodeContext, now: now)
        XCTAssertLessThanOrEqual(resolvedApple.count, 10)
        XCTAssertEqual(
            Set(resolvedApple),
            Set(["DictationTranscriber", "SmallDiffCore", "AnalysisContext"]),
            "INV-17: Apple On-Device must send ONLY unpadded high-precision active terms (no Safari noise padding)"
        )
        manager.setAdaptiveVocabularyEnabled(false)
        XCTAssertTrue(manager.resolvedVocabulary(for: vscodeContext, now: now).isEmpty)

        // 7. ACT-R + PMI anti-brittleness guard (Track 4A): 250 historical user corrections MUST NOT
        //    starve fresh unseen live-screen terms out of Apple's tight 100-term budget (eliminates
        //    the v0.5.6 pinnedThreshold=150 collapse where fresh-screen R@100 dropped to 0%).
        let bloatStorage = InMemoryConfigStorage()
        let bloatStore = AdaptiveVocabularyStore(storage: bloatStorage, maxStoredEntries: 20_500)
        let oldCorrections = (0..<250).map { "OldCorrectionTerm\($0)" }
        bloatStore.record(
            terms: oldCorrections,
            source: .userCorrection,
            appBundleID: "com.tinyspeck.slackmacgap",
            topicKeys: ["old_launch"],
            now: now.addingTimeInterval(-30 * 86_400)
        )
        let freshLiveTargets = ["蓝舟新模块", "KuehneSync", "SayKeyCore", "星河引擎"]
        let bloatAppleTop100 = bloatStore.rankTerms(
            for: VocabularyContext(
                appBundleID: "com.tinyspeck.slackmacgap",
                topicKeys: ["brand_new_thread"],
                liveTerms: freshLiveTargets
            ),
            limit: 100,
            now: now
        )
        for target in freshLiveTargets {
            XCTAssertTrue(
                bloatAppleTop100.prefix(20).contains(target),
                "INV-17 ACT-R: Fresh live-screen term '\(target)' must never be starved by 250 stale corrections"
            )
        }

        // 8. ACT-R + PMI specificity guard (Track 4B): a ubiquitous UI term seen across all 8 apps
        //    (16 total hits, 2 in WeChat) has near-zero app PMI and must rank below a genuinely
        //    WeChat-specific rare entity with 4x fewer total hits (4 hits in WeChat only).
        let pmiStorage = InMemoryConfigStorage()
        let pmiStore = AdaptiveVocabularyStore(storage: pmiStorage, maxStoredEntries: 1_000)
        let allApps = [
            "com.tencent.xinWeChat", "com.apple.Safari", "com.google.Chrome",
            "com.tinyspeck.slackmacgap", "com.microsoft.VSCode", "com.apple.dt.Xcode",
            "com.apple.mail", "md.obsidian"
        ]
        for app in allApps {
            pmiStore.record(terms: (0..<25).map { "\(app)_bg_\($0)" }, source: .windowContext, appBundleID: app, now: now.addingTimeInterval(-48 * 3_600))
            pmiStore.record(terms: ["GenericDashboard"], source: .windowContext, appBundleID: app, now: now.addingTimeInterval(-26 * 3_600))
            pmiStore.record(terms: ["GenericDashboard"], source: .windowContext, appBundleID: app, now: now.addingTimeInterval(-2 * 3_600))
        }
        for hoursAgo in [38.0, 26.0, 14.0, 2.0] {
            pmiStore.record(terms: ["徐汇园区"], source: .windowContext, appBundleID: "com.tencent.xinWeChat", now: now.addingTimeInterval(-hoursAgo * 3_600))
        }
        let wechatRanked = pmiStore.rankTerms(
            for: VocabularyContext(appBundleID: "com.tencent.xinWeChat"),
            limit: 50,
            now: now
        )
        let specificRank = wechatRanked.firstIndex(of: "徐汇园区") ?? Int.max
        let ubiquitousRank = wechatRanked.firstIndex(of: "GenericDashboard") ?? Int.max
        XCTAssertLessThan(
            specificRank,
            ubiquitousRank,
            "INV-17 PMI: App-specific rare term ('徐汇园区', 4 hits) must outrank ubiquitous cross-app noise ('GenericDashboard', 16 hits)"
        )

        // 9. PostDictationEditLearner v3 anti-pollution (including Chinese homophone function words)
        //    + full CJK proper-noun / transliteration recovery + ACT-R retrieval threshold gating.
        let nonEntityEdits: [(String, String)] = [
            ("我觉得这个方案挺好的", "我觉得这个方案非常不错"),
            ("大概下午三点左右发给你", "大概下午四点半左右发给你"),
            ("请帮我看一下这个文档", "麻烦帮我核对一下这份文档"),
            ("你再哪里等我", "你在哪里等我"),
            ("他做的很好看", "他做得很好看"),
            ("sounds great thanks for checking", "Sounds great, thanks for checking!"),
            ("I have finish the report already", "I have finished the report already"),
        ]
        for (orig, edited) in nonEntityEdits {
            XCTAssertTrue(
                PostDictationEditLearner.extractCorrectedTerms(insertedText: orig, updatedFieldText: edited).isEmpty,
                "INV-17: Non-entity edit '\(orig)' -> '\(edited)' must not pollute vocabulary"
            )
        }

        XCTAssertEqual(
            PostDictationEditLearner.extractCorrectedTerms(
                insertedText: "This process is based on the salt of the lytes in ether",
                updatedFieldText: "This process is based on the salt of the alkaloids in ether"
            ),
            ["alkaloids"],
            "INV-17: Rare English phonetic domain fixes must be learned"
        )
        #if canImport(NaturalLanguage)
        let zhFullEntityCases: [(String, String, String)] = [
            ("徐永浩以雷霆万钧之事缔造了一场震撼的秒杀之作", "徐永昊以雷霆万钧之事缔造了一场震撼的秒杀之作", "徐永昊"),
            ("李思达表示自己跟周云路并没有深仇大恨", "李斯达表示自己跟周云路并没有深仇大恨", "李斯达"),
            ("萨威申科宣布会再坚持一个冬奥会周期", "萨维申科宣布会再坚持一个冬奥会周期", "萨维申科"),
            ("哈特林今年保寿十字韧带伤势困扰", "哈特灵今年保寿十字韧带伤势困扰", "哈特灵"),
            ("著名双人滑运动员庞青和董建虽未正式宣布退役", "著名双人滑运动员庞清和董建虽未正式宣布退役", "庞清"),
            ("杨爱民被兴安警方刑事拘留", "杨爱明被兴安警方刑事拘留", "杨爱明"),
            ("朱胜伟报王思聪女友被速法官送达起诉书欲诉", "朱圣祎报王思聪女友被速法官送达起诉书欲诉", "朱圣祎"),
        ]
        for (cold, edited, expected) in zhFullEntityCases {
            XCTAssertEqual(
                PostDictationEditLearner.extractCorrectedTerms(insertedText: cold, updatedFieldText: edited),
                [expected],
                "INV-17: Chinese homophone fix must recover exact full entity '\(expected)'"
            )
        }
        #endif

        // High-precision contextual gating with ACT-R retrieval threshold (tau = -2.5):
        // returns ONLY active live + recent/recurring topic/app corrections, pruning months-old one-off noise.
        let gatedVSCode = store.rankTerms(
            for: vscodeContext,
            limit: 10,
            requireContextualSignal: true,
            now: now
        )
        XCTAssertEqual(
            Set(gatedVSCode),
            Set(["DictationTranscriber", "SmallDiffCore", "AnalysisContext"]),
            "INV-17: High-precision contextual gating must not pad Apple hints with unrelated background terms"
        )
    }
}
