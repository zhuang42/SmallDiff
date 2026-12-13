import XCTest
@testable import SmallDiffCore

final class EvalSuiteTests: XCTestCase {
    private func repoRootURL() -> URL {
        // Tests/SmallDiffCoreTests/EvalSuiteTests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testDatasetLoadsAndReferenceOraclePassesEveryCase() throws {
        let datasetURL = repoRootURL().appendingPathComponent("Evals/smalldiff_eval_v1.json")
        let dataset = try EvalDataset.load(from: datasetURL)
        XCTAssertGreaterThanOrEqual(dataset.cases.count, 40)

        var seenIDs = Set<String>()
        var results: [EvalCaseResult] = []
        for item in dataset.cases {
            XCTAssertTrue(seenIDs.insert(item.id).inserted, "Duplicate eval ID: \(item.id)")
            if item.expectedAction == .looksGood {
                let res = EvalScorer.evaluate(evalCase: item, outcome: .looksGood, latencyMs: 120)
                XCTAssertTrue(res.passed, "looks_good case failed: \(item.id) -> \(res.failures)")
                results.append(res)
            } else {
                XCTAssertFalse(item.referenceOutputs.isEmpty, "Missing reference output for \(item.id)")
                for ref in item.referenceOutputs {
                    let segments = WordDiffEngine.diff(original: item.input, revised: ref)
                    let outcome: RefineOutcome = .refined(original: item.input, revised: ref, segments: segments)
                    let res = EvalScorer.evaluate(evalCase: item, outcome: outcome, latencyMs: 280)
                    XCTAssertTrue(res.passed, "Reference '\(ref)' failed \(item.id): \(res.failures)")
                }
                let firstRef = item.referenceOutputs[0]
                let outcome: RefineOutcome = .refined(
                    original: item.input,
                    revised: firstRef,
                    segments: WordDiffEngine.diff(original: item.input, revised: firstRef)
                )
                results.append(EvalScorer.evaluate(evalCase: item, outcome: outcome, latencyMs: 280))
            }
        }

        let summary = EvalScorer.summarize(modelLabel: "oracle", provider: "test", results: results)
        XCTAssertEqual(summary.passedCases, dataset.cases.count)
        XCTAssertEqual(summary.falsePositives, 0)
        XCTAssertTrue(summary.proactiveReady)

        let markdown = EvalScorer.formatMarkdownReport(summaries: [summary])
        XCTAssertTrue(markdown.contains("# SmallDiff Model Evaluation Report"))
        XCTAssertTrue(markdown.contains("**PASS**"))
    }

    func testScorerCatchesFalsePositiveOverEditingAndFailsProactiveGate() {
        let lgCase = EvalCase(
            id: "lg_test",
            category: .mustBeLooksGood,
            style: .minimal,
            input: "I might need another day.",
            expectedAction: .looksGood
        )
        let badOutcome: RefineOutcome = .refined(
            original: lgCase.input,
            revised: "I will probably require an additional day.",
            segments: WordDiffEngine.diff(original: lgCase.input, revised: "I will probably require an additional day.")
        )
        let res = EvalScorer.evaluate(evalCase: lgCase, outcome: badOutcome, latencyMs: 300)
        XCTAssertFalse(res.passed)
        XCTAssertTrue(res.failures.first?.contains("False positive") == true)

        let summary = EvalScorer.summarize(modelLabel: "chatty-model", provider: "test", results: [res])
        XCTAssertEqual(summary.falsePositiveRate, 1.0, accuracy: 0.001)
        XCTAssertFalse(summary.proactiveReady)
    }

    func testScorerCatchesDroppedInvariantsAndChatter() {
        let invCase = EvalCase(
            id: "inv_test",
            category: .invariants,
            style: .minimal,
            input: "Can you explain me why retry_count is 3?",
            expectedAction: .changed,
            mustPreserveSubstrings: ["retry_count", "3", "?"],
            mustNotContain: ["explain me", "because"]
        )
        let badRevised = "Sure, here is the fix: retry count is 3 because of backoff."
        let outcome: RefineOutcome = .refined(
            original: invCase.input,
            revised: badRevised,
            segments: WordDiffEngine.diff(original: invCase.input, revised: badRevised)
        )
        let res = EvalScorer.evaluate(evalCase: invCase, outcome: outcome, latencyMs: 250)
        XCTAssertFalse(res.passed)
        XCTAssertGreaterThanOrEqual(res.failures.count, 3)
    }

    func testFullSentenceRewriteHeuristicSeparatesMinimalFromChinglish() {
        let minimalOrig = "I'll probally miss standup today."
        let minimalRev = "I'll probably miss standup today."
        let minimalOutcome: RefineOutcome = .refined(
            original: minimalOrig,
            revised: minimalRev,
            segments: WordDiffEngine.diff(original: minimalOrig, revised: minimalRev)
        )
        XCTAssertFalse(minimalOutcome.isFullSentenceRewrite)
        XCTAssertLessThan(minimalOutcome.wordChangeRatio, 0.45)

        let chinglishOrig = "Please help me review this PR when you are convenient."
        let nativeRev = "Could you take a look at this PR when you get a chance?"
        let nativeOutcome: RefineOutcome = .refined(
            original: chinglishOrig,
            revised: nativeRev,
            segments: WordDiffEngine.diff(original: chinglishOrig, revised: nativeRev)
        )
        XCTAssertTrue(nativeOutcome.isFullSentenceRewrite)
    }

    func testStylePromptBuilderAndConfigPersistence() throws {
        XCTAssertNotEqual(
            RefinePromptBuilder.systemPrompt(for: .minimal),
            RefinePromptBuilder.systemPrompt(for: .native)
        )
        XCTAssertTrue(RefinePromptBuilder.systemPrompt(for: .native).contains("Chinglish"))

        // Backward-compatible decoding without defaultStyle key defaults to .minimal
        let legacyJSON = #"{"provider":"ollama","baseURLString":"http://127.0.0.1:11434","modelName":"gemma4:e4b","timeoutSeconds":15}"#
        let decoded = try JSONDecoder().decode(ServiceConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.defaultStyle, .minimal)

        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let manager = ServiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .macOSDefault)
        manager.updateDefaultStyle(.native)
        XCTAssertEqual(manager.activeConfig.defaultStyle, .native)
        manager.reloadFromStorage()
        XCTAssertEqual(manager.activeConfig.defaultStyle, .native)
    }

    @MainActor
    func testSessionControllerSwitchStyleReRefinesWithNewStyle() async throws {
        final class RecordingStyleClient: RefineServiceClient, @unchecked Sendable {
            private let lock = NSLock()
            private var _styles: [RefineStyle] = []
            var recordedStyles: [RefineStyle] {
                lock.lock(); defer { lock.unlock() }
                return _styles
            }

            func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
                try await refine(selectedText: selectedText, style: config.defaultStyle, config: config, apiKey: apiKey)
            }

            func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
                lock.lock(); _styles.append(style); lock.unlock()
                switch style {
                case .minimal:
                    return .looksGood
                case .native:
                    let revised = "Could you review this PR when you get a chance?"
                    return .refined(original: selectedText, revised: revised, segments: WordDiffEngine.diff(original: selectedText, revised: revised))
                }
            }

            func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
                ConnectionTestResult(endpointDescription: "http://127.0.0.1:11434", modelName: config.modelName, locality: .loopback, detail: "OK")
            }
        }

        let client = RecordingStyleClient()
        let manager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: .macOSDefault,
            client: client
        )
        let controller = RefineSessionController(client: client, configManager: manager)
        let anchor = SelectionAnchor(sourceID: "field-1", selectedText: "Please help me review this PR when you are convenient.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false, style: .minimal))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.activeStyle, .minimal)
        if case .preview(_, let outcome, _, _) = controller.state {
            XCTAssertEqual(outcome, .looksGood)
        } else {
            XCTFail("Expected preview after minimal refine, got \(controller.state)")
        }

        XCTAssertTrue(controller.switchStyle(.native, currentAnchor: anchor))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.activeStyle, .native)
        XCTAssertEqual(client.recordedStyles, [.minimal, .native])
        if case .preview(_, let outcome, _, let isStale) = controller.state {
            XCTAssertFalse(isStale)
            XCTAssertEqual(outcome.revisedText, "Could you review this PR when you get a chance?")
        } else {
            XCTFail("Expected preview after native switch, got \(controller.state)")
        }

        // Switching style when selection disappeared (currentAnchor == nil) MUST mark the session stale.
        XCTAssertTrue(controller.switchStyle(.minimal, currentAnchor: nil))
        try await Task.sleep(nanoseconds: 50_000_000)
        if case .preview(_, _, _, let isStale) = controller.state {
            XCTAssertTrue(isStale, "Expected nil currentAnchor during switchStyle to mark session stale")
        } else {
            XCTFail("Expected stale preview after nil-anchor switchStyle, got \(controller.state)")
        }
    }

    func testEvalScorerNormalizesQuotesEnforcesNumericBoundariesAndGatesIncompleteRuns() {
        // Curly apostrophe should satisfy plain ASCII apostrophe requirement
        let quoteCase = EvalCase(
            id: "quote_test",
            category: .certaintyPreservation,
            style: .minimal,
            input: "I probally won't attend.",
            expectedAction: .changed,
            mustPreserveSubstrings: ["probably", "won't"],
            mustNotContain: ["probally"]
        )
        let curlyRev = "I probably won’t attend."
        let curlyOutcome: RefineOutcome = .refined(
            original: quoteCase.input,
            revised: curlyRev,
            segments: WordDiffEngine.diff(original: quoteCase.input, revised: curlyRev)
        )
        XCTAssertTrue(EvalScorer.evaluate(evalCase: quoteCase, outcome: curlyOutcome, latencyMs: 100).passed)

        // Numeric invariant "3" must NOT match "30"
        let numCase = EvalCase(
            id: "num_test",
            category: .invariants,
            style: .minimal,
            input: "Set retry_count to 3.",
            expectedAction: .changed,
            mustPreserveSubstrings: ["retry_count", "3"]
        )
        let wrongNum = "Set retry_count to 30."
        let numOutcome: RefineOutcome = .refined(
            original: numCase.input,
            revised: wrongNum,
            segments: WordDiffEngine.diff(original: numCase.input, revised: wrongNum)
        )
        XCTAssertFalse(EvalScorer.evaluate(evalCase: numCase, outcome: numOutcome, latencyMs: 100).passed)

        // Incomplete eval subset (1 passing case) must NOT pass Proactive Gate
        let partialSummary = EvalScorer.summarize(
            modelLabel: "partial",
            provider: "test",
            results: [EvalScorer.evaluate(evalCase: quoteCase, outcome: curlyOutcome, latencyMs: 100)]
        )
        XCTAssertFalse(partialSummary.proactiveReady)
    }

    @MainActor
    func testSwitchStyleEnforcesExternalConsentWhenProviderSwitchedMidSession() async throws {
        final class StubClient: RefineServiceClient, @unchecked Sendable {
            func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
                .looksGood
            }
            func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
                .looksGood
            }
            func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
                ConnectionTestResult(endpointDescription: config.displayDestination, modelName: config.modelName, locality: .external, detail: "OK")
            }
        }

        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let client = StubClient()
        let manager = ServiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .macOSDefault, client: client)
        let controller = RefineSessionController(client: client, configManager: manager)
        let anchor = SelectionAnchor(sourceID: "field-1", selectedText: "I might need another day.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false, style: .minimal))
        try await Task.sleep(nanoseconds: 50_000_000)

        // Mid-session switch to an unconsented external API
        _ = await manager.testAndApply(
            draftConfig: ServiceConfig(provider: .openAICompatible, baseURLString: "https://api.openai.com/v1", modelName: "gpt-4.1-mini"),
            draftAPIKey: "sk-test"
        )
        XCTAssertTrue(controller.switchStyle(.native, currentAnchor: anchor))
        if case .awaitingExternalConsent(let destination, _, _) = controller.state {
            XCTAssertTrue(destination.contains("api.openai.com"))
        } else {
            XCTFail("Expected awaitingExternalConsent when switching style onto unconsented external host, got \(controller.state)")
        }
    }
}
