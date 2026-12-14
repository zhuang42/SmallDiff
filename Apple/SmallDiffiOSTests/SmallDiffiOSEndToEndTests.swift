import Foundation
import XCTest
import SmallDiffCore
@testable import SmallDiffiOS

@MainActor
final class MockKeyboardDocumentProxy: KeyboardDocumentProxy {
    var documentIdentifier: UUID
    var fullText: String
    var selectionRange: NSRange?
    var isSecureTextEntryField: Bool = false
    var hidesContext = false

    init(documentIdentifier: UUID = UUID(), fullText: String = "", selectionRange: NSRange? = nil) {
        self.documentIdentifier = documentIdentifier
        self.fullText = fullText
        self.selectionRange = selectionRange
    }

    var selectedText: String? {
        guard let range = selectionRange,
              range.length > 0,
              NSMaxRange(range) <= (fullText as NSString).length else {
            return nil
        }
        return (fullText as NSString).substring(with: range)
    }

    var documentContextBeforeInput: String? {
        if hidesContext { return nil }
        let loc = selectionRange?.location ?? (fullText as NSString).length
        guard loc > 0, loc <= (fullText as NSString).length else { return "" }
        return (fullText as NSString).substring(to: loc)
    }

    var documentContextAfterInput: String? {
        if hidesContext { return nil }
        let end = selectionRange.map { NSMaxRange($0) } ?? (fullText as NSString).length
        guard end >= 0, end <= (fullText as NSString).length else { return "" }
        return (fullText as NSString).substring(from: end)
    }

    func insertText(_ text: String) {
        let ns = fullText as NSString
        if let range = selectionRange, NSMaxRange(range) <= ns.length {
            fullText = ns.replacingCharacters(in: range, with: text)
            selectionRange = NSRange(location: range.location + (text as NSString).length, length: 0)
        } else {
            fullText += text
            selectionRange = NSRange(location: (fullText as NSString).length, length: 0)
        }
    }

    func deleteBackward() {
        let ns = fullText as NSString
        if let range = selectionRange, range.length > 0, NSMaxRange(range) <= ns.length {
            fullText = ns.replacingCharacters(in: range, with: "")
            selectionRange = NSRange(location: range.location, length: 0)
            return
        }
        let cursor = selectionRange?.location ?? ns.length
        guard cursor > 0 else { return }
        let deleteRange = NSRange(location: cursor - 1, length: 1)
        fullText = ns.replacingCharacters(in: deleteRange, with: "")
        selectionRange = NSRange(location: cursor - 1, length: 0)
    }
}

private final class StubKeyboardClient: RefineServiceClient, @unchecked Sendable {
    var callCount = 0
    var handler: ((String) async throws -> RefineOutcome)?

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        callCount += 1
        if let handler {
            return try await handler(selectedText)
        }
        return .looksGood
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(endpointDescription: config.displayDestination, modelName: config.modelName, locality: .localNetwork, detail: "OK")
    }
}

@MainActor
final class SmallDiffiOSEndToEndTests: XCTestCase {
    private func makeModel(
        proxy: MockKeyboardDocumentProxy,
        hasFullAccess: Bool,
        config: ServiceConfig = ServiceConfig(provider: .ollama, baseURLString: "http://192.168.1.20:11434", modelName: "llama3.2"),
        voiceConfig: VoiceServiceConfig = .iOSDefault,
        drafts: VoiceDraftStore = VoiceDraftStore(directory: nil),
        client: StubKeyboardClient = StubKeyboardClient(),
        initialInputMode: KeyboardInputMode? = nil
    ) -> (KeyboardStateModel, StubKeyboardClient) {
        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: config,
            client: client
        )
        let voiceConfigManager = VoiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: voiceConfig
        )
        let model = KeyboardStateModel(
            proxy: proxy,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: client,
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: true,
            drafts: drafts,
            initialInputMode: initialInputMode
        )
        return (model, client)
    }

    /// Verifies State 1 of iPhone acceptance: Unprivileged (Allow Full Access OFF).
    func testUnprivilegedModeAllowsEnglishTypingDeleteAndBlocksNetworkRefine() {
        let proxy = MockKeyboardDocumentProxy(fullText: "Hi ")
        let (model, client) = makeModel(proxy: proxy, hasFullAccess: false)

        // Full Access OFF automatically starts in offline QWERTY mode (Guideline 4.4.1).
        XCTAssertEqual(model.inputMode, .qwerty)

        // Basic English typing & delete must work without Full Access.
        model.typeText("there!")
        XCTAssertEqual(proxy.fullText, "Hi there!")
        model.backspace()
        XCTAssertEqual(proxy.fullText, "Hi there")

        // Select text and tap Refine -> must NOT make any network call; prompts for Full Access.
        proxy.selectionRange = NSRange(location: 0, length: 8)
        model.syncSelectionFromProxy()
        model.tapRefine()

        XCTAssertEqual(client.callCount, 0)
        if case .error(_, .fullAccessRequired, false) = model.sessionState {
            // Expected
        } else {
            XCTFail("Expected .fullAccessRequired, got \(model.sessionState)")
        }
    }

    /// Verifies State 2 of iPhone acceptance: Authorized in-place replacement in Notes/Messages draft.
    func testAuthorizedInPlaceReplacementOnlyMutatesSelectionAndNeverAutoSends() async throws {
        let originalFull = "Hey team, I’ll probally miss standup today. Thanks!"
        let selectedPart = "I’ll probally miss standup today."
        let range = (originalFull as NSString).range(of: selectedPart)
        let proxy = MockKeyboardDocumentProxy(fullText: originalFull, selectionRange: range)

        let client = StubKeyboardClient()
        client.handler = { text in
            let revised = "I’ll probably miss standup today."
            return .refined(
                original: text,
                revised: revised,
                segments: WordDiffEngine.diff(original: text, revised: revised)
            )
        }
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: true, client: client)

        model.tapRefine()
        try await waitUntil { !model.sessionState.isLoading }

        // Before confirmation, original text in Notes/Messages MUST remain untouched.
        XCTAssertEqual(proxy.fullText, originalFull)
        XCTAssertTrue(model.sessionState.canReplace)

        // INV-01: Preview opens with inline word diff visible by default (`showDiff == true`).
        if case .preview(_, _, true, false) = model.sessionState {
            // Expected default
        } else {
            XCTFail("INV-01: Expected showDiff == true by default, got \(model.sessionState)")
        }

        // Toggle to Clean (`false`) and back to Diff (`true`).
        model.toggleDiff()
        if case .preview(_, _, false, false) = model.sessionState {
            // Expected Clean view
        } else {
            XCTFail("Expected showDiff == false after toggling Clean")
        }
        model.toggleDiff()
        if case .preview(_, _, true, false) = model.sessionState {
            // Expected Diff view restored
        } else {
            XCTFail("Expected showDiff == true after toggling Diff back on")
        }

        // Confirm Replace -> ONLY selection changes, no trailing newline / auto-send.
        XCTAssertTrue(model.confirmReplace())
        XCTAssertEqual(proxy.fullText, "Hey team, I’ll probably miss standup today. Thanks!")
        XCTAssertEqual(model.sessionState, .idle)
    }

    /// Verifies State 3 of iPhone acceptance: LAN Ollama unreachable retains original text and allows Retry.
    func testLANUnreachableRetainsOriginalAndSupportsRetry() async throws {
        let original = "Can you explain me why retry_count is 3?"
        let proxy = MockKeyboardDocumentProxy(
            fullText: original,
            selectionRange: NSRange(location: 0, length: (original as NSString).length)
        )

        var attempt = 0
        let client = StubKeyboardClient()
        client.handler = { text in
            attempt += 1
            if attempt == 1 {
                throw RefineError.localNetworkUnavailable("Cannot reach Mac Ollama on LAN.")
            }
            let revised = "Can you explain to me why retry_count is 3?"
            return .refined(original: text, revised: revised, segments: WordDiffEngine.diff(original: text, revised: revised))
        }
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: true, client: client)

        model.tapRefine()
        try await waitUntil { !model.sessionState.isLoading }
        XCTAssertEqual(proxy.fullText, original)
        if case .error(_, .localNetworkUnavailable, false) = model.sessionState {
            // Expected
        } else {
            XCTFail("Expected .localNetworkUnavailable error")
        }

        model.retry()
        try await waitUntil { !model.sessionState.isLoading }
        XCTAssertTrue(model.confirmReplace())
        XCTAssertEqual(proxy.fullText, "Can you explain to me why retry_count is 3?")
    }

    func testSwitchingInputFieldOrKeyboardDisablesReplaceAndDropsLateResponse() async throws {
        let original = "I’ll probally miss standup today."
        let proxy = MockKeyboardDocumentProxy(
            fullText: original,
            selectionRange: NSRange(location: 0, length: (original as NSString).length)
        )
        let client = StubKeyboardClient()
        client.handler = { text in
            let revised = "I’ll probably miss standup today."
            return .refined(original: text, revised: revised, segments: WordDiffEngine.diff(original: text, revised: revised))
        }
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: true, client: client)

        model.tapRefine()
        try await waitUntil { !model.sessionState.isLoading }
        XCTAssertTrue(model.sessionState.canReplace)

        // Simulate switching to a different input field (documentIdentifier changes).
        proxy.documentIdentifier = UUID()
        model.syncSelectionFromProxy()

        XCTAssertFalse(model.sessionState.canReplace)
        XCTAssertFalse(model.confirmReplace())
        XCTAssertEqual(proxy.fullText, original)
    }

    func testPasswordFieldNeverEnablesOrTriggersRefine() {
        let proxy = MockKeyboardDocumentProxy(fullText: "my-secret-password", selectionRange: NSRange(location: 0, length: 18))
        proxy.isSecureTextEntryField = true
        let (model, client) = makeModel(proxy: proxy, hasFullAccess: true)

        XCTAssertFalse(model.canTapRefine)
        model.tapRefine()
        XCTAssertEqual(client.callCount, 0)
        XCTAssertEqual(model.sessionState, .idle)
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 3.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for async keyboard state")
    }
}

extension SmallDiffiOSEndToEndTests {
    private func temporaryStore(
        lifetimeSeconds: TimeInterval = VoiceDraftStore.defaultLifetimeSeconds,
        now: @escaping () -> Date = { Date() }
    ) -> VoiceDraftStore {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        return VoiceDraftStore(directory: path, lifetimeSeconds: lifetimeSeconds, now: now)
    }

    func testVoiceFirstDefaultModeToggleQWERTYAndLiveNotificationDraft() throws {
        let store = temporaryStore()
        let proxy = MockKeyboardDocumentProxy(fullText: "", selectionRange: NSRange(location: 0, length: 0))
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: true, drafts: store)

        // Voice-First by default when Full Access is ON!
        XCTAssertEqual(model.inputMode, .voice)
        XCTAssertEqual(model.voiceEngineBadge, "Gemini Live · 实时")

        // 1-tap toggle to QWERTY and back
        model.toggleInputMode()
        XCTAssertEqual(model.inputMode, .qwerty)
        model.toggleInputMode()
        XCTAssertEqual(model.inputMode, .voice)

        // Live Darwin notification auto-surfaces ready bilingual draft in Voice Pad without inserting blindly
        let text = "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。"
        try store.publish(text, providerLabel: "Gemini Live · 实时")
        model.refreshPendingDraftFromNotification()
        XCTAssertEqual(model.previewDraft?.text, text)
        XCTAssertEqual(proxy.fullText, "")

        // Discard permanently removes the pending draft
        model.discardDraft()
        XCTAssertNil(model.previewDraft)
        XCTAssertNil(store.pending())
    }

    func testDraftRequiresPreviewAndInsertsOnlyOnceWithoutRefining() throws {
        let store = temporaryStore()
        let text = "跟蓝舟说一下，QuickNote 先不要 merge。"
        try store.publish(text, providerLabel: "GPT · 中英混杂")
        let proxy = MockKeyboardDocumentProxy(fullText: "AB", selectionRange: NSRange(location: 1, length: 0))

        // In QWERTY mode, explicit openDraft() is required before insertDraft()
        let (qwertyModel, client) = makeModel(
            proxy: proxy,
            hasFullAccess: true,
            drafts: store,
            initialInputMode: .qwerty
        )
        qwertyModel.refreshOnAppear(hasFullAccess: true, needsInputModeSwitchKey: true)
        XCTAssertNil(qwertyModel.previewDraft)
        XCTAssertFalse(qwertyModel.insertDraft())
        qwertyModel.openDraft()
        XCTAssertEqual(qwertyModel.previewDraft?.text, text)
        XCTAssertEqual(proxy.fullText, "AB")
        XCTAssertTrue(qwertyModel.insertDraft())
        XCTAssertFalse(qwertyModel.insertDraft())
        XCTAssertNil(store.pending())
        XCTAssertEqual(proxy.fullText, "A" + text + "B")
        XCTAssertEqual(client.callCount, 0)
    }

    func testVoicePadAutoSurfacesDraftForOneTapInsertThenInlineRefine() async throws {
        let store = temporaryStore()
        let dictated = "I’ll probally miss standup today."
        try store.publish(dictated, providerLabel: "GPT · 中英混杂")
        let proxy = MockKeyboardDocumentProxy(fullText: "", selectionRange: NSRange(location: 0, length: 0))

        let client = StubKeyboardClient()
        client.handler = { text in
            let revised = "I’ll probably miss standup today."
            return .refined(original: text, revised: revised, segments: WordDiffEngine.diff(original: text, revised: revised))
        }
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: true, drafts: store, client: client)

        // Returning to Voice Pad immediately surfaces the ready preview card for 1-tap insertion
        model.refreshOnAppear(hasFullAccess: true, needsInputModeSwitchKey: true)
        XCTAssertEqual(model.previewDraft?.text, dictated)
        XCTAssertEqual(proxy.fullText, "", "Never blindly inserts before user taps Insert at Cursor")

        // 1-tap Insert at Cursor
        XCTAssertTrue(model.insertDraft())
        XCTAssertEqual(proxy.fullText, dictated)

        // Select the inserted English text -> tap Refine -> Confirm Replace
        proxy.selectionRange = NSRange(location: 0, length: (dictated as NSString).length)
        model.syncSelectionFromProxy()
        model.tapRefine()
        try await waitUntil { !model.sessionState.isLoading }
        XCTAssertTrue(model.confirmReplace())
        XCTAssertEqual(proxy.fullText, "I’ll probably miss standup today.")
    }

    func testDraftRejectsSelectionHiddenContextSecureFieldAndMissingAccess() throws {
        let store = temporaryStore()
        let draft = try store.publish("Hello")
        let proxy = MockKeyboardDocumentProxy(fullText: "  ")
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: false, drafts: store)
        model.refreshOnAppear(hasFullAccess: false, needsInputModeSwitchKey: true)
        XCTAssertNil(model.availableDraft)
        model.refreshOnAppear(hasFullAccess: true, needsInputModeSwitchKey: true)
        proxy.selectionRange = NSRange(location: 0, length: 1)
        model.openDraft()
        XCTAssertNil(model.previewDraft)
        proxy.selectionRange = nil
        proxy.hidesContext = true
        model.openDraft()
        XCTAssertNil(model.previewDraft)
        proxy.hidesContext = false
        model.openDraft()
        proxy.isSecureTextEntryField = true
        XCTAssertFalse(model.insertDraft())
        XCTAssertEqual(store.pending(), draft)
        XCTAssertEqual(proxy.fullText, "  ")
    }

    func testDraftRejectsChangedTargetCancellationAndKeyboardSwitch() throws {
        let store = temporaryStore()
        try store.publish("Hello")
        let proxy = MockKeyboardDocumentProxy(fullText: "AB")
        let (model, _) = makeModel(proxy: proxy, hasFullAccess: true, drafts: store)
        model.refreshOnAppear(hasFullAccess: true, needsInputModeSwitchKey: true)
        XCTAssertNotNil(model.previewDraft)
        proxy.documentIdentifier = UUID()
        XCTAssertFalse(model.insertDraft())
        model.openDraft()
        proxy.selectionRange = NSRange(location: 1, length: 0)
        XCTAssertFalse(model.insertDraft())
        model.openDraft()
        model.closeDraft()
        XCTAssertFalse(model.insertDraft())
        model.openDraft()
        model.handleKeyboardDismissed()
        XCTAssertFalse(model.insertDraft())
        XCTAssertEqual(proxy.fullText, "AB")
    }

    func testDraftExpiryAndReplacementPreserveNewerDraft() throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = temporaryStore { now }
        XCTAssertThrowsError(try store.publish("  "))
        XCTAssertThrowsError(try VoiceDraftStore(directory: nil).publish("x"))
        let first = try store.publish("first")
        let next = try store.publish("second")
        XCTAssertFalse(store.take(first))
        XCTAssertEqual(store.pending(), next)
        now.addTimeInterval(60)
        XCTAssertEqual(store.pending(), next, "90-second TTL should remain valid after 60s")
        now.addTimeInterval(30)
        XCTAssertFalse(store.take(next))
        XCTAssertNil(store.pending())
    }

    func testTwoKeyboardsCannotConsumeSameDraft() throws {
        let store = temporaryStore()
        try store.publish("hello")
        let first = MockKeyboardDocumentProxy()
        let second = MockKeyboardDocumentProxy()
        let (a, _) = makeModel(proxy: first, hasFullAccess: true, drafts: store)
        let (b, _) = makeModel(proxy: second, hasFullAccess: true, drafts: store)
        for model in [a, b] {
            model.refreshOnAppear(hasFullAccess: true, needsInputModeSwitchKey: true)
            XCTAssertNotNil(model.previewDraft)
        }
        XCTAssertTrue(a.insertDraft())
        XCTAssertFalse(b.insertDraft())
        XCTAssertEqual(first.fullText, "hello")
        XCTAssertEqual(second.fullText, "")
    }
}
