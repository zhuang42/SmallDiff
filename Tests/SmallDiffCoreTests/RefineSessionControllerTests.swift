import Foundation
import XCTest
@testable import SmallDiffCore

private final class StubRefineClient: RefineServiceClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _sentTexts: [String] = []
    var onRefine: ((String, ServiceConfig, String?) async throws -> RefineOutcome)?
    var onTest: ((ServiceConfig, String?) async throws -> ConnectionTestResult)?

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

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        lock.lock()
        _callCount += 1
        _sentTexts.append(selectedText)
        lock.unlock()
        if let onRefine {
            return try await onRefine(selectedText, config, apiKey)
        }
        return .looksGood
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        if let onTest {
            return try await onTest(config, apiKey)
        }
        return ConnectionTestResult(endpointDescription: config.displayDestination, modelName: config.modelName, locality: .loopback, detail: "OK")
    }
}

@MainActor
final class RefineSessionControllerTests: XCTestCase {
    private func makeHarness(
        defaultConfig: ServiceConfig = .macOSDefault,
        client: StubRefineClient = StubRefineClient()
    ) -> (RefineSessionController, ServiceConfigManager, StubRefineClient) {
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: defaultConfig,
            client: client
        )
        let controller = RefineSessionController(client: client, configManager: configManager)
        return (controller, configManager, client)
    }

    func testPasswordFieldAndEmptySelectionNeverTriggerRequests() {
        let (controller, _, client) = makeHarness()
        let anchor = SelectionAnchor(sourceID: "field-1", selectedText: "secret123")

        XCTAssertFalse(controller.requestRefine(anchor: anchor, isSecureField: true))
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(client.callCount, 0)

        let emptyAnchor = SelectionAnchor(sourceID: "field-1", selectedText: "   \n ")
        XCTAssertFalse(controller.requestRefine(anchor: emptyAnchor, isSecureField: false))
        XCTAssertEqual(client.callCount, 0)
    }

    func testIOSWithoutFullAccessDoesNotSendNetworkRequest() {
        let (controller, _, client) = makeHarness(defaultConfig: .iOSDefault)
        let anchor = SelectionAnchor(sourceID: "doc-1", selectedText: "I’ll probally miss standup today.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false, hasFullAccess: false))
        XCTAssertEqual(client.callCount, 0)
        if case .error(_, let error, _) = controller.state {
            XCTAssertEqual(error, .fullAccessRequired)
        } else {
            XCTFail("Expected .fullAccessRequired error state")
        }
    }

    func testSingleFlightPreventsDuplicateSubmissionAndCancelDropsLateResponse() async throws {
        let client = StubRefineClient()
        let responseGate = AsyncStream<Void>.makeStream()
        client.onRefine = { text, _, _ in
            for await _ in responseGate.stream {
                break
            }
            let revised = "I’ll probably miss standup today."
            return .refined(
                original: text,
                revised: revised,
                segments: WordDiffEngine.diff(original: text, revised: revised)
            )
        }

        let (controller, _, _) = makeHarness(client: client)
        let anchor = SelectionAnchor(sourceID: "textedit-1", selectedText: "I’ll probally miss standup today.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        XCTAssertTrue(controller.state.isLoading)

        // Duplicate submission while loading must be rejected.
        XCTAssertFalse(controller.requestRefine(anchor: anchor, isSecureField: false))

        // Cancel while in flight.
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)

        // Release late response after cancel and wait briefly for task completion.
        responseGate.continuation.yield(())
        responseGate.continuation.finish()
        try await Task.sleep(nanoseconds: 50_000_000)

        // Late response must NOT reopen preview or mutate state.
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(client.callCount, 1)
    }

    func testSelectionChangeDisablesReplacementAndBlocksBlindPaste() async throws {
        let client = StubRefineClient()
        client.onRefine = { text, _, _ in
            let revised = "I’ll probably miss standup today."
            return .refined(
                original: text,
                revised: revised,
                segments: WordDiffEngine.diff(original: text, revised: revised)
            )
        }
        let (controller, _, _) = makeHarness(client: client)
        let anchor = SelectionAnchor(
            sourceID: "chrome-textarea",
            selectedText: "I’ll probally miss standup today.",
            rangeLocation: 0,
            rangeLength: 33,
            contextDigest: SelectionAnchor.localDigest("I’ll probally miss standup today.")
        )

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(controller.state.canReplace)

        // Notify that selection changed in host app.
        let mutatedAnchor = SelectionAnchor(
            sourceID: "chrome-textarea",
            selectedText: "Different text",
            rangeLocation: 5,
            rangeLength: 14,
            contextDigest: SelectionAnchor.localDigest("Different text")
        )
        controller.notifySelectionChanged(currentAnchor: mutatedAnchor)
        XCTAssertFalse(controller.state.canReplace)

        let prep = controller.prepareReplacement(currentAnchor: mutatedAnchor)
        XCTAssertEqual(prep, .failure(.selectionChanged))
    }

    func testFirstTimeExternalEndpointRequiresConsentBeforeSending() async throws {
        let client = StubRefineClient()
        client.onRefine = { _, _, _ in .looksGood }

        let (controller, configManager, _) = makeHarness(defaultConfig: .iOSDefault, client: client)
        let anchor = SelectionAnchor(sourceID: "notes-1", selectedText: "I might need another day.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        XCTAssertEqual(client.callCount, 0)
        guard case .awaitingExternalConsent(let destination, let originKey, _) = controller.state else {
            return XCTFail("Expected external consent gate")
        }
        XCTAssertEqual(destination, "https://generativelanguage.googleapis.com")
        XCTAssertEqual(originKey, "https://generativelanguage.googleapis.com")

        // Approve consent -> sends request and persists consent for future calls.
        XCTAssertTrue(controller.approveExternalConsentAndProceed(currentAnchor: anchor))
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(client.callCount, 1)
        XCTAssertTrue(configManager.hasConsented(toOrigin: "https://generativelanguage.googleapis.com"))
        if case .preview(_, .looksGood, _, false) = controller.state {
            // Expected
        } else {
            XCTFail("Expected looksGood preview, got \(controller.state)")
        }

        // Subsequent request to the same external origin should send directly without re-prompting.
        controller.dismiss()
        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(client.callCount, 2)
    }

    func testTimeoutErrorRetainsStateAndSupportsRetry() async throws {
        let client = StubRefineClient()
        var attempt = 0
        client.onRefine = { text, _, _ in
            attempt += 1
            if attempt == 1 {
                throw RefineError.timeout
            }
            let revised = "Can you explain to me why retry_count is 3?"
            return .refined(
                original: text,
                revised: revised,
                segments: WordDiffEngine.diff(original: text, revised: revised)
            )
        }

        let (controller, _, _) = makeHarness(client: client)
        let anchor = SelectionAnchor(sourceID: "msg-1", selectedText: "Can you explain me why retry_count is 3?")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        try await Task.sleep(nanoseconds: 50_000_000)
        guard case .error(_, .timeout, false) = controller.state else {
            return XCTFail("Expected .timeout error")
        }

        XCTAssertTrue(controller.retry(currentAnchor: anchor))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(controller.state.canReplace)
        let prep = controller.prepareReplacement(currentAnchor: anchor)
        XCTAssertEqual(prep, .success("Can you explain to me why retry_count is 3?"))
    }

    func testOnDeviceProviderSkipsExternalConsentGate() async throws {
        let client = StubRefineClient()
        client.onRefine = { _, _, _ in .looksGood }
        let (controller, _, _) = makeHarness(defaultConfig: ServicePreset.appleOnDevice.config, client: client)
        let anchor = SelectionAnchor(sourceID: "textedit-ondevice", selectedText: "I might need another day.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(client.callCount, 1)
        if case .preview(_, .looksGood, _, false) = controller.state {
            // Expected
        } else {
            XCTFail("Expected direct looksGood preview without consent prompt, got \(controller.state)")
        }
    }
}
