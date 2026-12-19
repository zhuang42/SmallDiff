import AVFoundation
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
    var isReadyForInput: Bool = true
    var hidesContext = false
    var insertCallHistory: [String] = []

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
        insertCallHistory.append(text)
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
        guard cursor > 0, cursor <= ns.length else { return }
        let deleteRange = ns.rangeOfComposedCharacterSequence(at: cursor - 1)
        fullText = ns.replacingCharacters(in: deleteRange, with: "")
        selectionRange = NSRange(location: deleteRange.location, length: 0)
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

// MARK: - Route A Deterministic Test Doubles

private final class StubAudioSessionController: IOSAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    var configureCount = 0
    var deactivateCount = 0
    var shouldThrowOnConfigure = false

    func configureAndActivateForBackgroundHold() throws {
        try lock.withLock {
            configureCount += 1
            if shouldThrowOnConfigure {
                throw NSError(domain: NSOSStatusErrorDomain, code: 560557684, userInfo: nil)
            }
        }
    }

    func deactivate() {
        lock.withLock { deactivateCount += 1 }
    }
}

private final class StubAudioCaptureController: IOSAudioCaptureControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _isRunning = false
    private var _isCapturing = false
    private var _onChunk: (@Sendable (Float, Data?) -> Void)?

    var startIdleTapCount = 0
    var stopTapCount = 0
    var resetEngineCount = 0
    var stubDrainedSamples = 16_000

    var isRunning: Bool {
        lock.withLock { _isRunning }
    }

    func setRunning(_ running: Bool) {
        lock.withLock { _isRunning = running }
    }

    func startIdleTap() throws {
        lock.withLock {
            startIdleTapCount += 1
            _isRunning = true
        }
    }

    func setCapturing(
        _ active: Bool,
        maxDurationSeconds: Int,
        onChunk: (@Sendable (Float, Data?) -> Void)?
    ) -> (leftoverChunk: Data?, totalSamples: Int) {
        lock.withLock {
            if active {
                _isCapturing = true
                _onChunk = onChunk
                return (nil, 0)
            } else {
                let wasCapturing = _isCapturing
                _isCapturing = false
                _onChunk = nil
                return wasCapturing ? (Data([0x01, 0x00]), stubDrainedSamples) : (nil, 0)
            }
        }
    }

    func emitAudio(level: Float, chunk: Data? = Data([0x10, 0x00])) {
        let handler = lock.withLock { _isCapturing ? _onChunk : nil }
        handler?(level, chunk)
    }

    func stopTapAndEngine() {
        lock.withLock {
            stopTapCount += 1
            _isCapturing = false
            _isRunning = false
            _onChunk = nil
        }
    }

    func resetEngine() {
        lock.withLock {
            resetEngineCount += 1
            _isCapturing = false
            _isRunning = false
            _onChunk = nil
        }
    }
}

private actor StubDictationSession: VoiceDictationSession {
    let request: VoiceDictationRequest
    private let resultText: String
    private let interimText: String?
    private var eventCallback: (@Sendable (VoiceStreamEvent) -> Void)?
    private(set) var fedByteCount = 0
    private(set) var cancelled = false

    init(request: VoiceDictationRequest, interimText: String?, resultText: String) {
        self.request = request
        self.interimText = interimText
        self.resultText = resultText
    }

    func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        self.eventCallback = onEvent
        onEvent(.connected)
        if let interimText {
            onEvent(.interim(interimText))
        }
    }

    func feedPCM16(_ pcmData: Data) async {
        fedByteCount += pcmData.count
    }

    func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        if cancelled { throw VoiceError.cancelled }
        return VoiceTranscriptionResult(
            text: resultText,
            latencyMilliseconds: 180,
            providerLabel: request.config.engine.shortBadge,
            audioDurationSeconds: audioDurationSeconds
        )
    }

    func cancel() async {
        cancelled = true
    }
}

private final class StubDictationProvider: VoiceDictationProvider, @unchecked Sendable {
    private let lock = NSLock()
    var interimText: String?
    var resultText: String = "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。"
    private(set) var requests: [VoiceDictationRequest] = []

    func makeSession(request: VoiceDictationRequest) throws -> any VoiceDictationSession {
        lock.withLock {
            requests.append(request)
            return StubDictationSession(request: request, interimText: interimText, resultText: resultText)
        }
    }

    func testConnection(config: VoiceServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(endpointDescription: config.displayDestination, modelName: config.modelName, locality: .external, detail: "OK")
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

@MainActor
final class SmallDiffiOSEndToEndTests: XCTestCase {
    private func temporaryChannel(clock: MutableClock = MutableClock()) -> SayKeyBridgeChannel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("saykey-bridge-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return SayKeyBridgeChannel(
            directory: dir,
            now: { clock.now },
            postSignal: { _ in }
        )
    }

    private func makeModel(
        proxy: MockKeyboardDocumentProxy,
        hasFullAccess: Bool,
        config: ServiceConfig = ServiceConfig(provider: .ollama, baseURLString: "http://192.168.1.20:11434", modelName: "llama3.2"),
        voiceConfig: VoiceServiceConfig = .iOSDefault,
        channel: SayKeyBridgeChannel? = nil,
        clock: MutableClock = MutableClock(),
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
            channel: channel ?? temporaryChannel(clock: clock),
            now: { clock.now },
            enableDarwinObserver: false,
            initialInputMode: initialInputMode
        )
        return (model, client)
    }

    // MARK: - Existing Core Invariant Tests (INV-01, INV-03, INV-04, INV-13)

    /// Verifies State 1 of iPhone acceptance: Unprivileged (Allow Full Access OFF, INV-13).
    func testUnprivilegedModeAllowsEnglishTypingDeleteAndBlocksNetworkRefine() {
        let proxy = MockKeyboardDocumentProxy(fullText: "Hi ")
        let (model, client) = makeModel(proxy: proxy, hasFullAccess: false)

        XCTAssertEqual(model.inputMode, .qwerty)

        model.typeText("there!")
        XCTAssertEqual(proxy.fullText, "Hi there!")
        model.backspace()
        XCTAssertEqual(proxy.fullText, "Hi there")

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

    /// Verifies State 2 of iPhone acceptance: Authorized in-place replacement in Notes/Messages draft (INV-01).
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

        XCTAssertEqual(proxy.fullText, originalFull)
        XCTAssertTrue(model.sessionState.canReplace)

        // INV-01: Preview opens with inline word diff visible by default (`showDiff == true`).
        if case .preview(_, _, true, false) = model.sessionState {
            // Expected default
        } else {
            XCTFail("INV-01: Expected showDiff == true by default, got \(model.sessionState)")
        }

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

    // MARK: - Route A (INV-20): No-App-Switch In-Keyboard Voice Dictation

    func testINV20_EndToEndInKeyboardDictationStreamingAutoInsertAckCleanupAndOneTapUndo() async throws {
        let clock = MutableClock()
        let channel = temporaryChannel(clock: clock)
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        try secrets.saveSecret("AIzaTestKeyForRouteA", forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)

        let voiceConfig = VoiceServiceConfig.iOSDefault
        let voiceConfigManager = VoiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: voiceConfig)
        if let origin = voiceConfig.originKey {
            voiceConfigManager.recordConsent(forOrigin: origin)
        }
        let refineConfigManager = ServiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .iOSDefault)

        let sessionCtrl = StubAudioSessionController()
        let captureCtrl = StubAudioCaptureController()
        let audioHolder = BackgroundAudioHolder(
            sessionController: sessionCtrl,
            captureController: captureCtrl,
            observeSystemNotifications: false
        )
        let provider = StubDictationProvider()
        provider.interimText = "跟蓝舟说一下，QuickNote"
        provider.resultText = "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。"

        let host = SayKeyDictationHost(
            voiceConfigManager: voiceConfigManager,
            refineConfigManager: refineConfigManager,
            channel: channel,
            audioHolder: audioHolder,
            dictationProvider: provider,
            requestMicPermission: { true },
            idleTimeoutSeconds: 300,
            heartbeatIntervalSeconds: 60,
            now: { clock.now },
            enableDarwinObserver: false
        )

        let initialPrefix = "发给蓝舟关于 SmallDiff："
        let proxy = MockKeyboardDocumentProxy(
            fullText: initialPrefix,
            selectionRange: NSRange(location: (initialPrefix as NSString).length, length: 0)
        )
        let keyboard = KeyboardStateModel(
            proxy: proxy,
            configManager: refineConfigManager,
            voiceConfigManager: voiceConfigManager,
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: channel,
            now: { clock.now },
            enableDarwinObserver: false
        )

        // 1. Before host is armed, tapping primary button opens smalldiff://dictate once.
        var openedURLs: [URL] = []
        XCTAssertEqual(keyboard.dictationUIState, .off)
        keyboard.tapVoicePrimaryAction { openedURLs.append($0) }
        XCTAssertEqual(openedURLs, [SayKeyBridgeURL.dictateURL])

        // 2. Host activates background audio keepalive -> keyboard immediately sees `.ready`.
        await host.activate(fromKeyboardLaunch: true)
        XCTAssertEqual(host.phase, .ready)
        XCTAssertTrue(host.showReturnToAppBanner)
        XCTAssertEqual(sessionCtrl.configureCount, 1)
        XCTAssertEqual(captureCtrl.startIdleTapCount, 1)

        keyboard.syncHostState()
        XCTAssertTrue(keyboard.isHostAlive)
        XCTAssertEqual(keyboard.dictationUIState, .ready)

        // 3. User taps Speak directly in keyboard -> ZERO app-switch URL opened!
        openedURLs.removeAll()
        keyboard.tapVoicePrimaryAction { openedURLs.append($0) }
        XCTAssertTrue(openedURLs.isEmpty, "Once armed, speaking in keyboard MUST NOT switch apps")
        XCTAssertEqual(channel.readCommand()?.action, .start)
        XCTAssertTrue(channel.readCommand()?.contextBefore?.contains("SmallDiff") ?? false)

        // 4. Host consumes `.start` -> records & streams partial captions back to keyboard.
        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .recording && !host.livePartialText.isEmpty }
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertTrue(provider.requests[0].contextTerms.contains("SmallDiff"))

        keyboard.syncHostState()
        if case .recording(_, let partial, _, false) = keyboard.dictationUIState {
            XCTAssertEqual(partial, "跟蓝舟说一下，QuickNote")
        } else {
            XCTFail("Expected live .recording state with streaming partial, got \(keyboard.dictationUIState)")
        }

        // 5. User taps Stop in keyboard -> host finalizes -> keyboard auto-inserts at cursor + writes ACK!
        keyboard.tapVoicePrimaryAction { openedURLs.append($0) }
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertEqual(channel.readCommand()?.action, .stop)

        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .done }

        keyboard.syncHostState()
        XCTAssertEqual(
            proxy.fullText,
            "发给蓝舟关于 SmallDiff：跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。"
        )
        XCTAssertTrue(keyboard.canUndoLastInsertion)
        XCTAssertNil(keyboard.recoveryTranscript)
        XCTAssertEqual(channel.readAck()?.resultID, 1)

        // 6. Host receives ACK -> immediately clears resultText from disk & returns to `.ready`.
        host.handleIncomingAck()
        XCTAssertEqual(host.phase, .ready)
        XCTAssertNil(channel.readState()?.resultText)

        // 7. Duplicate sync never double-inserts.
        keyboard.syncHostState()
        XCTAssertEqual(
            proxy.fullText,
            "发给蓝舟关于 SmallDiff：跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。"
        )

        // 8. 1-tap Undo cleanly removes ONLY the inserted utterance.
        XCTAssertTrue(keyboard.undoLastInsertion())
        XCTAssertEqual(proxy.fullText, "发给蓝舟关于 SmallDiff：")
        XCTAssertFalse(keyboard.canUndoLastInsertion)
        XCTAssertFalse(keyboard.undoLastInsertion())

        await host.end()
    }

    func testINV20_LongTranscriptChunksAt120CharsAndVoiceEditUndoRestoresOriginalSelection() async throws {
        // 1. Verify chunking threshold (>160 chars split at 120 chars)
        let longText = String(repeating: "a", count: 120) + String(repeating: "b", count: 120) + String(repeating: "c", count: 50)
        XCTAssertEqual(KeyboardTextChunker.chunks(for: longText).map(\.count), [120, 120, 50])
        XCTAssertEqual(KeyboardTextChunker.chunks(for: "short text"), ["short text"])

        let clock = MutableClock()
        let channel = temporaryChannel(clock: clock)
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        try secrets.saveSecret("AIzaTestKeyForVoiceEdit", forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)
        let voiceConfig = VoiceServiceConfig.iOSDefault
        let voiceConfigManager = VoiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: voiceConfig)
        if let origin = voiceConfig.originKey {
            voiceConfigManager.recordConsent(forOrigin: origin)
        }
        let refineConfigManager = ServiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .iOSDefault)

        let audioHolder = BackgroundAudioHolder(
            sessionController: StubAudioSessionController(),
            captureController: StubAudioCaptureController(),
            observeSystemNotifications: false
        )
        let provider = StubDictationProvider()
        provider.resultText = longText

        let host = SayKeyDictationHost(
            voiceConfigManager: voiceConfigManager,
            refineConfigManager: refineConfigManager,
            channel: channel,
            audioHolder: audioHolder,
            dictationProvider: provider,
            requestMicPermission: { true },
            heartbeatIntervalSeconds: 60,
            now: { clock.now },
            enableDarwinObserver: false
        )
        await host.activate()

        // Test chunked insert for >160 chars
        let proxy = MockKeyboardDocumentProxy(fullText: "", selectionRange: NSRange(location: 0, length: 0))
        let keyboard = KeyboardStateModel(
            proxy: proxy,
            configManager: refineConfigManager,
            voiceConfigManager: voiceConfigManager,
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: channel,
            now: { clock.now },
            enableDarwinObserver: false
        )
        keyboard.syncHostState()
        keyboard.startDictation()
        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .recording }
        keyboard.stopDictation()
        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .done }

        keyboard.syncHostState()
        XCTAssertEqual(proxy.fullText, longText)
        XCTAssertEqual(proxy.insertCallHistory.map(\.count), [120, 120, 50])
        host.handleIncomingAck()

        // 2. Test selected-text single-pass Voice Edit + lossless 1-tap Undo restoring original selection
        proxy.fullText = "Prefix [send it tomorrow] suffix"
        let selectedRange = (proxy.fullText as NSString).range(of: "send it tomorrow")
        proxy.selectionRange = selectedRange
        proxy.insertCallHistory.removeAll()
        keyboard.syncSelectionFromProxy()
        XCTAssertTrue(keyboard.canVoiceEditSelection)

        provider.resultText = "share it by Wednesday"
        keyboard.startDictation()
        XCTAssertEqual(channel.readCommand()?.selectedText, "send it tomorrow")
        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .recording }
        XCTAssertEqual(provider.requests.last?.sourceText, "send it tomorrow")

        keyboard.stopDictation()
        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .done }

        keyboard.syncHostState()
        XCTAssertEqual(proxy.fullText, "Prefix [share it by Wednesday] suffix")
        XCTAssertTrue(keyboard.canUndoLastInsertion)

        XCTAssertTrue(keyboard.undoLastInsertion())
        XCTAssertEqual(proxy.fullText, "Prefix [send it tomorrow] suffix")

        await host.end()
    }

    func testINV20_ChangedFieldOrDismissedKeyboardNeverBlindInsertsAndShowsRecoveryCard() async throws {
        let clock = MutableClock()
        let channel = temporaryChannel(clock: clock)
        let proxy = MockKeyboardDocumentProxy(fullText: "Field A: ", selectionRange: NSRange(location: 9, length: 0))
        let (keyboard, _) = makeModel(proxy: proxy, hasFullAccess: true, channel: channel, clock: clock)

        // Seed armed host state
        channel.writeState(
            SayKeyHostState(
                phase: .ready,
                aliveUntil: clock.now.timeIntervalSince1970 + 10,
                idleExpiresAt: clock.now.timeIntervalSince1970 + 300,
                commandID: 0,
                audioLevel: 0,
                elapsedSeconds: 0,
                partialText: "",
                resultID: 0,
                resultText: nil,
                resultTimestamp: nil,
                engineBadge: "Gemini Live · 实时",
                isVoiceEdit: false,
                errorMessage: nil,
                needsCloudConsent: false
            )
        )
        keyboard.syncHostState()
        keyboard.startDictation()
        let startedCmdID = channel.readCommand()?.id ?? 1

        // User switches to Field B before transcription completes!
        proxy.documentIdentifier = UUID()
        proxy.fullText = "Field B: "
        proxy.selectionRange = NSRange(location: 9, length: 0)
        keyboard.syncSelectionFromProxy()

        // Host finishes turn -> INV-03: MUST NOT blind-insert into Field B; MUST show recovery card.
        channel.writeState(
            SayKeyHostState(
                phase: .done,
                aliveUntil: clock.now.timeIntervalSince1970 + 10,
                idleExpiresAt: clock.now.timeIntervalSince1970 + 300,
                commandID: startedCmdID,
                audioLevel: 0,
                elapsedSeconds: 2,
                partialText: "",
                resultID: 1,
                resultText: "Dictated on Field A",
                resultTimestamp: clock.now.timeIntervalSince1970,
                engineBadge: "Gemini Live · 实时",
                isVoiceEdit: false,
                errorMessage: nil,
                needsCloudConsent: false
            )
        )
        keyboard.syncHostState()

        XCTAssertEqual(proxy.fullText, "Field B: ", "INV-03: Must NEVER blind-insert when documentIdentifier changed")
        XCTAssertEqual(keyboard.recoveryTranscript?.text, "Dictated on Field A")
        XCTAssertNil(channel.readAck(), "ACK waits until user explicitly inserts or discards recovery text")

        // Explicit 1-tap Insert places text safely in Field B and ACKs.
        XCTAssertTrue(keyboard.insertRecoveryTranscript())
        XCTAssertEqual(proxy.fullText, "Field B: Dictated on Field A")
        XCTAssertNil(keyboard.recoveryTranscript)
        XCTAssertEqual(channel.readAck()?.resultID, 1)
    }

    func testINV20_CloudConsentGateAndPasswordFieldHardBlock() async throws {
        let clock = MutableClock()
        let channel = temporaryChannel(clock: clock)
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        try secrets.saveSecret("AIzaUnconsentedKey", forAccount: SmallDiffStorageKeys.voiceAPIKeyAccount)

        // Do NOT record external consent -> INV-06 must block before creating any session!
        let voiceConfigManager = VoiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .iOSDefault)
        let refineConfigManager = ServiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .iOSDefault)
        let audioHolder = BackgroundAudioHolder(
            sessionController: StubAudioSessionController(),
            captureController: StubAudioCaptureController(),
            observeSystemNotifications: false
        )
        let provider = StubDictationProvider()
        let host = SayKeyDictationHost(
            voiceConfigManager: voiceConfigManager,
            refineConfigManager: refineConfigManager,
            channel: channel,
            audioHolder: audioHolder,
            dictationProvider: provider,
            requestMicPermission: { true },
            heartbeatIntervalSeconds: 60,
            now: { clock.now },
            enableDarwinObserver: false
        )
        await host.activate()

        let proxy = MockKeyboardDocumentProxy(fullText: "", selectionRange: NSRange(location: 0, length: 0))
        let keyboard = KeyboardStateModel(
            proxy: proxy,
            configManager: refineConfigManager,
            voiceConfigManager: voiceConfigManager,
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: channel,
            now: { clock.now },
            enableDarwinObserver: false
        )
        keyboard.syncHostState()
        keyboard.startDictation()
        host.pollPendingCommandIfNeeded()
        try await waitUntil { host.phase == .failed }

        XCTAssertEqual(provider.requests.count, 0, "INV-06: Must NEVER open network dictation session without consent")
        keyboard.syncHostState()
        if case .needsCloudConsent = keyboard.dictationUIState {
            var opened: [URL] = []
            keyboard.tapVoicePrimaryAction { opened.append($0) }
            XCTAssertEqual(opened, [SayKeyBridgeURL.consentURL])
        } else {
            XCTFail("Expected .needsCloudConsent UI state, got \(keyboard.dictationUIState)")
        }

        // Approving consent in host restores `.ready`.
        await host.approveCloudConsent()
        XCTAssertEqual(host.phase, .ready)
        keyboard.syncHostState()
        XCTAssertEqual(keyboard.dictationUIState, .ready)

        // INV-04: Password field strictly blocks voice start AND ignores late `.done` writes.
        proxy.isSecureTextEntryField = true
        proxy.fullText = "super-secret"
        keyboard.syncSelectionFromProxy()
        let prevCmdID = channel.readCommand()?.id
        keyboard.startDictation()
        XCTAssertEqual(channel.readCommand()?.id, prevCmdID, "INV-04: Password field must never send start command")

        channel.writeState(
            SayKeyHostState(
                phase: .done,
                aliveUntil: clock.now.timeIntervalSince1970 + 10,
                idleExpiresAt: clock.now.timeIntervalSince1970 + 300,
                commandID: prevCmdID ?? 0,
                audioLevel: 0,
                elapsedSeconds: 1,
                partialText: "",
                resultID: 99,
                resultText: "Should never enter password field",
                resultTimestamp: clock.now.timeIntervalSince1970,
                engineBadge: "Gemini Live · 实时",
                isVoiceEdit: false,
                errorMessage: nil,
                needsCloudConsent: false
            )
        )
        keyboard.syncHostState()
        XCTAssertEqual(proxy.fullText, "super-secret")
        XCTAssertNil(keyboard.recoveryTranscript)

        await host.end()
    }

    func testINV20_IdleTimeoutAutoReleasesMicAndExpiredHeartbeatShowsOff() async throws {
        let clock = MutableClock()
        let channel = temporaryChannel(clock: clock)
        let sessionCtrl = StubAudioSessionController()
        let captureCtrl = StubAudioCaptureController()
        let audioHolder = BackgroundAudioHolder(
            sessionController: sessionCtrl,
            captureController: captureCtrl,
            observeSystemNotifications: false
        )
        let host = SayKeyDictationHost(
            voiceConfigManager: VoiceConfigManager(storage: InMemoryConfigStorage(), secretStore: InMemorySecretStore()),
            refineConfigManager: ServiceConfigManager(storage: InMemoryConfigStorage(), secretStore: InMemorySecretStore(), defaultConfig: .iOSDefault),
            channel: channel,
            audioHolder: audioHolder,
            dictationProvider: StubDictationProvider(),
            requestMicPermission: { true },
            idleTimeoutSeconds: 300,
            heartbeatIntervalSeconds: 60,
            now: { clock.now },
            enableDarwinObserver: false
        )

        await host.activate()
        XCTAssertEqual(host.phase, .ready)
        XCTAssertTrue(audioHolder.isCurrentlyHeld)

        // At 4m59s idle: still armed!
        clock.advance(by: 299)
        await host.tickHeartbeat()
        XCTAssertEqual(host.phase, .ready)
        XCTAssertTrue(audioHolder.isCurrentlyHeld)
        XCTAssertEqual(sessionCtrl.deactivateCount, 0)

        // At 5m00s idle: automatically releases microphone and clears orange indicator!
        clock.advance(by: 2)
        await host.tickHeartbeat()
        XCTAssertEqual(host.phase, .off)
        XCTAssertFalse(audioHolder.isCurrentlyHeld)
        XCTAssertEqual(sessionCtrl.deactivateCount, 1)

        // Keyboard with expired heartbeat TTL also reports `.off`.
        let proxy = MockKeyboardDocumentProxy()
        let (keyboard, _) = makeModel(proxy: proxy, hasFullAccess: true, channel: channel, clock: clock)
        channel.writeState(
            SayKeyHostState(
                phase: .ready,
                aliveUntil: clock.now.timeIntervalSince1970 + 4.5,
                idleExpiresAt: clock.now.timeIntervalSince1970 + 300,
                commandID: 0,
                audioLevel: 0,
                elapsedSeconds: 0,
                partialText: "",
                resultID: 0,
                resultText: nil,
                resultTimestamp: nil,
                engineBadge: "Gemini Live · 实时",
                isVoiceEdit: false,
                errorMessage: nil,
                needsCloudConsent: false
            )
        )
        keyboard.syncHostState()
        XCTAssertTrue(keyboard.isHostAlive)

        clock.advance(by: 5.0)
        keyboard.syncHostState()
        XCTAssertFalse(keyboard.isHostAlive)
        XCTAssertEqual(keyboard.dictationUIState, .off)
    }

    func testINV20_BackgroundAudioHolderInterruptionMediaResetAndRouteChangeRecovery() async throws {
        let sessionCtrl = StubAudioSessionController()
        let captureCtrl = StubAudioCaptureController()
        let holder = BackgroundAudioHolder(
            sessionController: sessionCtrl,
            captureController: captureCtrl,
            observeSystemNotifications: false
        )

        let interruptExpectation = expectation(description: "interruption callback")
        holder.onCaptureInterrupted = { _ in interruptExpectation.fulfill() }

        try await holder.hold()
        XCTAssertTrue(holder.isCurrentlyHeld)
        XCTAssertEqual(sessionCtrl.configureCount, 1)
        XCTAssertEqual(captureCtrl.startIdleTapCount, 1)

        // Active capture drains without releasing background hold.
        try await holder.beginCapture(maxDurationSeconds: 60) { _, _ in }
        let drained = await holder.endCapture(releaseAfter: false)
        XCTAssertEqual(drained.totalSamples, 16_000)
        XCTAssertTrue(holder.isCurrentlyHeld)
        XCTAssertEqual(sessionCtrl.deactivateCount, 0)

        // Phone call interruption begins during active capture -> notifies, then re-arms on `.ended`.
        try await holder.beginCapture(maxDurationSeconds: 60) { _, _ in }
        holder.handleInterruption(type: .began)
        await fulfillment(of: [interruptExpectation], timeout: 2.0)

        holder.handleInterruption(type: .ended, options: .shouldResume)
        try await waitUntil { sessionCtrl.configureCount == 2 && captureCtrl.startIdleTapCount == 2 }
        XCTAssertTrue(holder.isCurrentlyHeld)

        // Media services reset -> tears down & rebuilds engine cleanly.
        holder.handleMediaServicesReset()
        try await waitUntil { captureCtrl.resetEngineCount == 1 && captureCtrl.startIdleTapCount == 3 }
        XCTAssertTrue(holder.isCurrentlyHeld)

        // Route configuration change when engine stops -> restarts idle tap cleanly.
        captureCtrl.setRunning(false)
        holder.handleEngineConfigurationChange()
        try await waitUntil { captureCtrl.startIdleTapCount == 4 }
        XCTAssertTrue(holder.isCurrentlyHeld)

        // Unrecoverable interruption loss -> fires `onSessionLost` & releases cleanly.
        let lostExpectation = expectation(description: "session lost")
        holder.onSessionLost = { _ in lostExpectation.fulfill() }
        sessionCtrl.shouldThrowOnConfigure = true
        holder.handleInterruption(type: .began)
        holder.handleInterruption(type: .ended, options: .shouldResume)
        await fulfillment(of: [lostExpectation], timeout: 2.0)
        XCTAssertFalse(holder.isCurrentlyHeld)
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
