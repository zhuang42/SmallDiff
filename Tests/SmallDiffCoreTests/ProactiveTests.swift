import Foundation
import XCTest
@testable import SmallDiffCore

private final class ProactiveStubClient: RefineServiceClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _sentTexts: [String] = []
    private var _sentStyles: [RefineStyle] = []
    var onRefine: ((String, RefineStyle, ServiceConfig) async throws -> RefineOutcome)?

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    var sentTexts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _sentTexts
    }

    var sentStyles: [RefineStyle] {
        lock.lock()
        defer { lock.unlock() }
        return _sentStyles
    }

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await refine(selectedText: selectedText, style: config.defaultStyle, config: config, apiKey: apiKey)
    }

    private func recordCall(text: String, style: RefineStyle) {
        lock.withLock {
            _callCount += 1
            _sentTexts.append(text)
            _sentStyles.append(style)
        }
    }

    func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        recordCall(text: selectedText, style: style)
        if let onRefine {
            return try await onRefine(selectedText, style, config)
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

final class ProactiveFilterAndConfigTests: XCTestCase {
    func testServiceConfigOnDeviceProactiveEligibilityAndCodableBackwardCompatibility() throws {
        XCTAssertTrue(ServiceConfig.appleOnDeviceDefault.supportsOnDeviceProactive)
        XCTAssertTrue(ServiceConfig.macOSDefault.supportsOnDeviceProactive)

        let localhostOpenAI = ServiceConfig(
            provider: .openAICompatible,
            baseURLString: "http://localhost:8080/v1",
            modelName: "local-llm"
        )
        XCTAssertTrue(localhostOpenAI.supportsOnDeviceProactive)

        let lanOllama = ServiceConfig(
            provider: .ollama,
            baseURLString: "http://192.168.1.42:11434",
            modelName: "gemma4:e4b"
        )
        XCTAssertFalse(lanOllama.supportsOnDeviceProactive, "LAN endpoints must not qualify for on-device-only Proactive")

        let cloudOpenAI = ServiceConfig(
            provider: .openAICompatible,
            baseURLString: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini",
            proactiveEnabled: true
        )
        XCTAssertFalse(cloudOpenAI.supportsOnDeviceProactive, "Cloud endpoints must never allow silent Proactive traffic")

        // Legacy v0.2.x JSON without `proactiveEnabled` must safely decode to `false` (opt-in).
        let legacyJSON = """
        {
          "provider": "ollama",
          "baseURLString": "http://127.0.0.1:11434",
          "modelName": "gemma4:e4b",
          "timeoutSeconds": 15,
          "defaultStyle": "native"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(ServiceConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedLegacy.proactiveEnabled)
        XCTAssertEqual(decodedLegacy.defaultStyle, .native)

        // Round-trip `proactiveEnabled: true`.
        var enabledConfig = ServiceConfig.macOSDefault
        enabledConfig.proactiveEnabled = true
        let encoded = try JSONEncoder().encode(enabledConfig)
        let roundTripped = try JSONDecoder().decode(ServiceConfig.self, from: encoded)
        XCTAssertTrue(roundTripped.proactiveEnabled)
    }

    func testPrefilterGuardrailsBlockUnsafeOrNonProseInputs() {
        let validSentence = "Please help me review this PR when you are convenient."

        // Cloud endpoint blocked
        XCTAssertEqual(
            ProactivePrefilter.evaluate(
                sentence: validSentence,
                bundleIdentifier: "com.apple.TextEdit",
                isLocalEndpoint: false,
                isLowPowerMode: false,
                elapsedIdleMs: 1_500
            ),
            .skip(reason: "requires_on_device_endpoint")
        )

        // Low Power Mode blocked
        XCTAssertEqual(
            ProactivePrefilter.evaluate(
                sentence: validSentence,
                bundleIdentifier: "com.apple.TextEdit",
                isLocalEndpoint: true,
                isLowPowerMode: true,
                elapsedIdleMs: 1_500
            ),
            .skip(reason: "low_power_mode")
        )

        // Terminals, IDEs, password managers, and launchers blocked
        for excludedApp in [
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "com.apple.dt.Xcode",
            "com.microsoft.VSCode",
            "com.1password.1password",
            "com.raycast.macos"
        ] {
            XCTAssertEqual(
                ProactivePrefilter.evaluate(
                    sentence: validSentence,
                    bundleIdentifier: excludedApp,
                    isLocalEndpoint: true,
                    isLowPowerMode: false,
                    elapsedIdleMs: 3_000
                ),
                .skip(reason: "excluded_app"),
                "Expected \(excludedApp) to be excluded from Proactive prose checks"
            )
        }

        // Too short, multiline, commands, URLs, code syntax, CJK-dominant text
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: "Looks good.", bundleIdentifier: "com.apple.Notes", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 3_000),
            .skip(reason: "too_short")
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: "First line sentence here.\nSecond line sentence here.", bundleIdentifier: "com.apple.Notes", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 3_000),
            .skip(reason: "multiline")
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: "git commit -m 'fix proactive debounce timing'", bundleIdentifier: "com.apple.Notes", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 3_000),
            .skip(reason: "command_or_url")
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: "https://github.com/zhuang42/SmallDiff/releases", bundleIdentifier: "com.apple.Notes", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 3_000),
            .skip(reason: "command_or_url")
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: "if (retryCount == 3) { return false }", bundleIdentifier: "com.apple.Notes", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 3_000),
            .skip(reason: "code_syntax")
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: "我觉得这个版本可以把 proactive 做成可选的。", bundleIdentifier: "com.apple.Notes", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 3_000),
            .skip(reason: "low_english_ratio")
        )
    }

    func testPrefilterEmpiricalDualTimingThresholds() {
        let punctuated = "I’ll probally miss standup today."
        let punctuatedQuoted = "He asked, \"Can you explain me why retry_count is 3?\""
        let unpunctuatedChat = "i will probally miss standup today"

        // Before 1.0s: even punctuated sentence waits
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: punctuated, bundleIdentifier: "com.apple.TextEdit", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 800),
            .skip(reason: "waiting_sentence_end_pause")
        )
        // At 1.0s: punctuated sentence qualifies immediately (Zhang et al., 2026)
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: punctuated, bundleIdentifier: "com.apple.TextEdit", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 1_000),
            .eligible(trigger: .sentenceEnd)
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: punctuatedQuoted, bundleIdentifier: "com.apple.TextEdit", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 1_000),
            .eligible(trigger: .sentenceEnd)
        )

        // Unpunctuated chat sentence waits past 1.0s L2 cognitive planning window, triggers at 2.2s
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: unpunctuatedChat, bundleIdentifier: "com.tinyspeck.slackmacgap", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 1_000),
            .skip(reason: "waiting_idle_pause")
        )
        XCTAssertEqual(
            ProactivePrefilter.evaluate(sentence: unpunctuatedChat, bundleIdentifier: "com.tinyspeck.slackmacgap", isLocalEndpoint: true, isLowPowerMode: false, elapsedIdleMs: 2_200),
            .eligible(trigger: .idlePause)
        )
    }

    func testSignificanceFilterSuppressesNitpicksAndAllowsMeaningfulImprovements() {
        // Suppressed: identical, typography-only, whitespace-only, casual-chat capitalization/period only
        XCTAssertFalse(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "I might need another day.",
            revised: "I might need another day."
        ))
        XCTAssertFalse(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "I'll probably miss standup today.",
            revised: "I’ll probably miss standup today."
        ))
        XCTAssertFalse(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "sounds good to me",
            revised: "Sounds good to me."
        ))
        XCTAssertFalse(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "can we sync tomorrow morning",
            revised: "Can we sync tomorrow morning?"
        ))

        // Suppressed: anti-chat wrappers & runaway multi-line responses
        XCTAssertFalse(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "Can you explain me why retry_count is 3?",
            revised: "Sure, here's the corrected version: Can you explain why retry_count is 3?"
        ))
        XCTAssertFalse(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "Can you explain me why retry_count is 3?",
            revised: "retry_count is 3 because the default backoff runs three attempts.\nLet me know if you want to change it."
        ))

        // Allowed: real typos, grammar fixes, Chinglish -> natural phrasing
        XCTAssertTrue(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "I'll probally miss standup today.",
            revised: "I'll probably miss standup today."
        ))
        XCTAssertTrue(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "Can you explain me why retry_count is 3?",
            revised: "Can you explain why retry_count is 3?"
        ))
        XCTAssertTrue(ProactiveSignificanceFilter.isWorthSurfacing(
            original: "Please help me review this PR when you are convenient.",
            revised: "Could you take a look at this PR when you get a chance?"
        ))
    }
}

@MainActor
final class ProactiveSuggestionControllerTests: XCTestCase {
    private func makeHarness(
        config: ServiceConfig,
        autoFadeSeconds: TimeInterval = 14.0,
        onRefine: @escaping (String, RefineStyle, ServiceConfig) async throws -> RefineOutcome
    ) -> (ProactiveSuggestionController, ProactiveStubClient, ServiceConfigManager) {
        let client = ProactiveStubClient()
        client.onRefine = onRefine
        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: config,
            client: client
        )
        let controller = ProactiveSuggestionController(
            client: client,
            configManager: configManager,
            autoFadeSeconds: autoFadeSeconds
        )
        return (controller, client, configManager)
    }

    func testOptInDisabledCloudAndSecureFieldNeverTriggerModelCalls() {
        var disabledConfig = ServiceConfig.macOSDefault
        disabledConfig.proactiveEnabled = false
        let (disabledController, disabledClient, _) = makeHarness(config: disabledConfig) { _, _, _ in .looksGood }
        let anchor = SelectionAnchor(sourceID: "TextEdit:1", selectedText: "I'll probally miss standup today.")

        XCTAssertFalse(disabledController.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_500
        ))
        XCTAssertEqual(disabledClient.callCount, 0)
        XCTAssertEqual(disabledController.state, .idle)

        // Cloud endpoint blocked even if proactiveEnabled == true
        let cloudConfig = ServiceConfig(
            provider: .openAICompatible,
            baseURLString: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini",
            proactiveEnabled: true
        )
        let (cloudController, cloudClient, _) = makeHarness(config: cloudConfig) { _, _, _ in .looksGood }
        XCTAssertFalse(cloudController.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_500
        ))
        XCTAssertEqual(cloudClient.callCount, 0)

        // Secure password field blocked even with local enabled config
        var localEnabled = ServiceConfig.macOSDefault
        localEnabled.proactiveEnabled = true
        let (localController, localClient, _) = makeHarness(config: localEnabled) { _, _, _ in .looksGood }
        XCTAssertFalse(localController.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: true,
            isLowPowerMode: false,
            elapsedIdleMs: 1_500
        ))
        XCTAssertEqual(localClient.callCount, 0)
    }

    func testSilentUnlessHelpfulTransitionsReadyAndPromotesZeroLatencyIntoSession() async throws {
        var config = ServiceConfig.macOSDefault
        config.defaultStyle = .native
        config.proactiveEnabled = true

        let original = "Please help me review this PR when you are convenient."
        let revised = "Could you take a look at this PR when you get a chance?"

        let (controller, client, configManager) = makeHarness(config: config) { text, _, _ in
            .refined(
                original: text,
                revised: revised,
                segments: WordDiffEngine.diff(original: text, revised: revised)
            )
        }

        var observedStates: [ProactiveState] = []
        controller.onStateChange = { observedStates.append($0) }

        let anchor = SelectionAnchor(
            sourceID: "TextEdit:1",
            selectedText: original,
            rangeLocation: 0,
            rangeLength: original.utf16.count,
            contextDigest: SelectionAnchor.localDigest(original)
        )

        let launched = controller.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_000
        )
        XCTAssertTrue(launched)
        // Must remain silently .idle while inference runs — never shows a loading spinner.
        XCTAssertEqual(controller.state, .idle)

        try await waitUntil { controller.state.isVisible }
        XCTAssertEqual(client.callCount, 1)
        XCTAssertEqual(client.sentStyles, [.native])
        XCTAssertEqual(controller.state.readySuggestion?.revisedText, revised)
        XCTAssertEqual(controller.state.readySuggestion?.trigger, .sentenceEnd)

        // Consume and promote into RefineSessionController in 0ms with ZERO extra LLM calls!
        let session = RefineSessionController(client: client, configManager: configManager)
        let ready = try XCTUnwrap(controller.consumeReadySuggestion())
        XCTAssertEqual(controller.state, .idle)

        let presented = session.presentPrecomputed(
            anchor: ready.anchor,
            outcome: ready.outcome,
            style: ready.style,
            isSecureField: false
        )
        XCTAssertTrue(presented)
        XCTAssertEqual(client.callCount, 1, "Promoting a pre-computed Proactive suggestion must not call the model again")
        XCTAssertEqual(session.activeStyle, .native)
        XCTAssertTrue(session.state.canReplace)

        // Replacement verification works identically to Passive mode.
        let prep = session.prepareReplacement(currentAnchor: anchor)
        XCTAssertEqual(prep, .success(revised))
        XCTAssertFalse(observedStates.isEmpty)
    }

    func testTrivialEditAndDismissedSentenceAreDeduplicatedViaHash() async throws {
        var config = ServiceConfig.macOSDefault
        config.proactiveEnabled = true

        // 1. Trivial casing/period nitpick stays silently .idle and is cached so it isn't re-evaluated.
        let (trivialController, trivialClient, _) = makeHarness(config: config) { text, _, _ in
            let nitpick = "Sounds good to me too."
            return .refined(original: text, revised: nitpick, segments: WordDiffEngine.diff(original: text, revised: nitpick))
        }
        let chatAnchor = SelectionAnchor(sourceID: "Slack:1", selectedText: "sounds good to me too")
        XCTAssertTrue(trivialController.evaluateCandidate(
            anchor: chatAnchor,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 2_200
        ))
        try await waitUntil { trivialClient.callCount == 1 }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(trivialController.state, .idle)
        XCTAssertEqual(trivialClient.callCount, 1)
        XCTAssertFalse(trivialController.evaluateCandidate(
            anchor: chatAnchor,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 2_200
        ), "Already-checked sentence must be skipped by hash dedupe")

        // 2. Explicitly dismissed suggestion is never re-suggested.
        let (dismissController, dismissClient, _) = makeHarness(config: config) { text, _, _ in
            let rev = "I'll probably miss standup today."
            return .refined(original: text, revised: rev, segments: WordDiffEngine.diff(original: text, revised: rev))
        }
        let typoAnchor = SelectionAnchor(sourceID: "TextEdit:2", selectedText: "I'll probally miss standup today.")
        XCTAssertTrue(dismissController.evaluateCandidate(
            anchor: typoAnchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_000
        ))
        try await waitUntil { dismissController.state.isVisible }
        dismissController.dismissCurrentSuggestion()
        XCTAssertEqual(dismissController.state, .idle)

        XCTAssertFalse(dismissController.evaluateCandidate(
            anchor: typoAnchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_000
        ))
        XCTAssertEqual(dismissClient.callCount, 1)
    }

    func testTypingCancelsInFlightSuggestionAndAutoFadeClearsIgnoredChip() async throws {
        var config = ServiceConfig.macOSDefault
        config.proactiveEnabled = true

        // 1. Typing while inference is in flight prevents stale result from popping up.
        let (cancelController, _, _) = makeHarness(config: config) { text, _, _ in
            try await Task.sleep(nanoseconds: 80_000_000)
            let rev = "I'll probably miss standup today."
            return .refined(original: text, revised: rev, segments: WordDiffEngine.diff(original: text, revised: rev))
        }
        let anchor = SelectionAnchor(sourceID: "TextEdit:3", selectedText: "I'll probally miss standup today.")
        XCTAssertTrue(cancelController.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_000
        ))
        cancelController.notifyUserTyped()
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(cancelController.state, .idle, "Late response after user resumed typing must never appear")

        // 2. Ignored chip auto-fades cleanly without requiring explicit dismissal.
        let (fadeController, _, _) = makeHarness(config: config, autoFadeSeconds: 0.35) { text, _, _ in
            let rev = "I'll probably miss standup today."
            return .refined(original: text, revised: rev, segments: WordDiffEngine.diff(original: text, revised: rev))
        }
        var didBecomeVisible = false
        fadeController.onStateChange = { newState in
            if newState.isVisible {
                didBecomeVisible = true
            }
        }
        XCTAssertTrue(fadeController.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: 1_000
        ))
        try await waitUntil { didBecomeVisible }
        try await waitUntil { !fadeController.state.isVisible }
        XCTAssertEqual(fadeController.state, .idle)
    }

    func testServiceConfigManagerUpdateProactiveEnabledPersistsAndNotifies() {
        let storage = InMemoryConfigStorage()
        let client = ProactiveStubClient()
        let manager = ServiceConfigManager(
            storage: storage,
            secretStore: InMemorySecretStore(),
            defaultConfig: .macOSDefault,
            client: client
        )
        var callbackValues: [Bool] = []
        manager.onConfigChanged = { callbackValues.append($0.proactiveEnabled) }

        XCTAssertFalse(manager.activeConfig.proactiveEnabled)
        manager.updateProactiveEnabled(true)
        XCTAssertTrue(manager.activeConfig.proactiveEnabled)
        XCTAssertEqual(callbackValues, [true])

        let reloaded = ServiceConfigManager(
            storage: storage,
            secretStore: InMemorySecretStore(),
            defaultConfig: .macOSDefault,
            client: client
        )
        XCTAssertTrue(reloaded.activeConfig.proactiveEnabled)
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 2.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for proactive state condition")
    }
}
