import Foundation
import Observation
import SmallDiffCore
#if SMALLDIFF_IOS_TESTS
@testable import SmallDiffiOS
#endif

enum KeyboardInputMode: Equatable {
    case voice
    case qwerty
}

enum KeyboardDictationUIState: Equatable {
    case off
    case ready
    case recording(level: Float, partial: String, elapsed: Int, isVoiceEdit: Bool)
    case processing(isVoiceEdit: Bool)
    case needsCloudConsent(message: String)
    case failed(message: String)
}

struct KeyboardUndoInsertion: Equatable {
    let insertedCharacterCount: Int
    let replacedOriginalText: String?
    let documentID: UUID
    let previewText: String
}

struct KeyboardRecoveryTranscript: Equatable {
    let resultID: Int64
    let text: String
    let engineBadge: String
}

@MainActor
@Observable
final class KeyboardStateModel {
    static let pollIntervalSeconds: TimeInterval = 1.0

    private let channel: SayKeyBridgeChannel
    private let proxy: KeyboardDocumentProxy
    private let session: RefineSessionController
    private let configManager: ServiceConfigManager
    private let voiceConfigManager: VoiceConfigManager
    private let now: @Sendable () -> Date
    private let enableDarwinObserver: Bool

    private(set) var inputMode: KeyboardInputMode
    private(set) var sessionState: RefineSessionState = .idle
    private(set) var activeStyle: RefineStyle = .minimal
    private(set) var currentSelectionAnchor: SelectionAnchor?
    private(set) var isSecureField: Bool = false
    var hasFullAccess: Bool
    var needsInputModeSwitchKey: Bool

    private(set) var hostState: SayKeyHostState
    private(set) var recoveryTranscript: KeyboardRecoveryTranscript?
    private(set) var lastUndoInsertion: KeyboardUndoInsertion?
    private(set) var isKeyboardVisible: Bool = true
    var preferredOnDeviceLocale: String = "zh-CN"

    private var lastCommandID: Int64 = 0
    private var pendingCommandID: Int64?
    private var optimisticPhase: SayKeyHostState.Phase?
    private var optimisticIsVoiceEdit: Bool = false
    private var lastConsumedResultID: Int64 = 0

    private var recordingTurnActive: Bool = false
    private var recordingDocumentID: UUID?
    private var recordingSelectedText: String?
    private var recordingRawSelectedText: String?

    @ObservationIgnored private var stateObserver: DarwinSignalObserver?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    var isHostAlive: Bool {
        hasFullAccess && hostState.isAlive(at: now().timeIntervalSince1970)
    }

    var dictationUIState: KeyboardDictationUIState {
        guard isHostAlive else { return .off }

        // Apply optimistic immediate feedback until the host acknowledges our latest command ID.
        if let pendingID = pendingCommandID, hostState.commandID < pendingID, let optimistic = optimisticPhase {
            switch optimistic {
            case .recording:
                return .recording(level: 0.14, partial: "", elapsed: 0, isVoiceEdit: optimisticIsVoiceEdit)
            case .processing:
                return .processing(isVoiceEdit: optimisticIsVoiceEdit)
            default:
                break
            }
        }

        switch hostState.phase {
        case .off:
            return .off
        case .ready, .done:
            return .ready
        case .recording:
            return .recording(
                level: hostState.audioLevel,
                partial: hostState.partialText,
                elapsed: hostState.elapsedSeconds,
                isVoiceEdit: hostState.isVoiceEdit
            )
        case .processing:
            return .processing(isVoiceEdit: hostState.isVoiceEdit)
        case .failed:
            if hostState.needsCloudConsent {
                return .needsCloudConsent(
                    message: hostState.errorMessage ?? "Approve cloud speech once in SmallDiff to dictate."
                )
            }
            return .failed(message: hostState.errorMessage ?? "Dictation failed. Tap to try again.")
        }
    }

    var canTapRefine: Bool {
        !isSecureField
            && currentSelectionAnchor != nil
            && !sessionState.isLoading
    }

    var canVoiceEditSelection: Bool {
        hasFullAccess
            && !isSecureField
            && isHostAlive
            && currentSelectionAnchor != nil
            && voiceConfigManager.activeConfig.engine.supportsVoiceEditing
    }

    var canUndoLastInsertion: Bool {
        guard let undo = lastUndoInsertion else { return false }
        return hasFullAccess && !isSecureField && undo.documentID == proxy.documentIdentifier
    }

    var activeModelName: String {
        configManager.activeConfig.modelName
    }

    var voiceEngineBadge: String {
        if !hostState.engineBadge.isEmpty && isHostAlive {
            return hostState.engineBadge
        }
        return voiceConfigManager.activeConfig.engine.shortBadge
    }

    var voiceEngineDisplayName: String {
        voiceConfigManager.activeConfig.engine.displayName
    }

    var voiceModeSubtitle: String {
        let cfg = voiceConfigManager.activeConfig
        if cfg.engine.requiresNetwork {
            let script = cfg.simplifiedChinesePreferred ? "简体中文 + EN" : "中英混杂"
            return "\(cfg.engine.displayName) · \(script)"
        }
        return "Apple On-Device · Offline"
    }

    init(
        proxy: KeyboardDocumentProxy,
        configManager: ServiceConfigManager,
        voiceConfigManager: VoiceConfigManager = VoiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore()
        ),
        client: RefineServiceClient = LLMClient(),
        hasFullAccess: Bool,
        needsInputModeSwitchKey: Bool,
        channel: SayKeyBridgeChannel = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        enableDarwinObserver: Bool = false,
        initialInputMode: KeyboardInputMode? = nil,
        initialHostState: SayKeyHostState? = nil,
        initialRecoveryTranscript: KeyboardRecoveryTranscript? = nil,
        initialUndoInsertion: KeyboardUndoInsertion? = nil
    ) {
        self.channel = channel
        self.proxy = proxy
        self.configManager = configManager
        self.voiceConfigManager = voiceConfigManager
        self.now = now
        self.enableDarwinObserver = enableDarwinObserver
        self.session = RefineSessionController(client: client, configManager: configManager)
        self.activeStyle = configManager.activeConfig.defaultStyle
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        // Voice-First by default when Full Access is ON; immediately falls back to offline QWERTY when Full Access is OFF (INV-13).
        self.inputMode = initialInputMode ?? (hasFullAccess ? .voice : .qwerty)
        self.hostState = initialHostState ?? .off(engineBadge: voiceConfigManager.activeConfig.engine.shortBadge)
        self.recoveryTranscript = initialRecoveryTranscript
        self.lastUndoInsertion = initialUndoInsertion
        self.lastCommandID = channel.readCommand()?.id ?? 0
        self.lastConsumedResultID = max(
            channel.readAck()?.resultID ?? 0,
            initialHostState?.resultID ?? 0
        )

        self.session.onStateChange = { [weak self] newState in
            self?.sessionState = newState
        }
        self.session.onStyleChange = { [weak self] newStyle in
            self?.activeStyle = newStyle
        }
        syncSelectionFromProxy()
    }

    deinit {
        stateObserver?.invalidate()
        pollTask?.cancel()
    }

    // MARK: - Lifecycle

    func setInputMode(_ mode: KeyboardInputMode) {
        inputMode = mode
    }

    func toggleInputMode() {
        setInputMode(inputMode == .voice ? .qwerty : .voice)
    }

    func appear(hasFullAccess: Bool, needsInputModeSwitchKey: Bool) {
        isKeyboardVisible = true
        let accessChanged = self.hasFullAccess != hasFullAccess
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        if accessChanged && !hasFullAccess {
            inputMode = .qwerty
            clearDictationTransients()
        }
        configManager.reloadFromStorage()
        voiceConfigManager.reloadFromStorage()
        if !sessionState.isVisible {
            activeStyle = configManager.activeConfig.defaultStyle
        }
        syncSelectionFromProxy()
        syncHostState()
        startObservingHostIfNeeded()
    }

    /// Cancels in-flight Refine requests and pauses polling when keyboard is hidden/switched away.
    /// Does NOT tear down the background host mic session; if an active voice turn finishes while
    /// dismissed, its result lands safely in `recoveryTranscript` instead of blind-inserting (INV-03).
    func disappear() {
        isKeyboardVisible = false
        stopObservingHost()
        session.dismiss()
    }

    func syncSelectionFromProxy() {
        isSecureField = proxy.isSecureTextEntryField

        if isSecureField {
            lastUndoInsertion = nil
            recoveryTranscript = nil
        } else if let undo = lastUndoInsertion, undo.documentID != proxy.documentIdentifier {
            lastUndoInsertion = nil
        }

        let liveAnchor = KeyboardSelectionSnapshotBuilder.currentAnchor(from: proxy)
        currentSelectionAnchor = liveAnchor

        if sessionState.isVisible {
            session.notifySelectionChanged(currentAnchor: liveAnchor)
        }
    }

    // MARK: - Route A In-Keyboard Voice Dictation

    func tapVoicePrimaryAction(openContainerURL: (URL) -> Void) {
        guard hasFullAccess, !isSecureField else { return }
        syncHostState()

        switch dictationUIState {
        case .off:
            openContainerURL(SayKeyBridgeURL.dictateURL)
        case .needsCloudConsent:
            openContainerURL(SayKeyBridgeURL.consentURL)
        case .ready, .failed:
            startDictation()
        case .recording:
            stopDictation()
        case .processing:
            break
        }
    }

    func startDictation() {
        guard hasFullAccess, !isSecureField, isHostAlive else { return }
        syncSelectionFromProxy()
        if sessionState.isVisible {
            session.dismiss()
        }

        lastUndoInsertion = nil
        recoveryTranscript = nil

        let rawSelection = proxy.selectedText
        let trimmedSelection: String? = {
            guard let raw = rawSelection?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  voiceConfigManager.activeConfig.engine.supportsVoiceEditing else {
                return nil
            }
            return raw
        }()

        let contextBefore = proxy.documentContextBeforeInput.map { String($0.suffix(400)) }
        let cmdID = allocateCommandID()
        recordingTurnActive = true
        recordingDocumentID = proxy.documentIdentifier
        recordingSelectedText = trimmedSelection
        recordingRawSelectedText = trimmedSelection != nil ? rawSelection : nil
        pendingCommandID = cmdID
        optimisticPhase = .recording
        optimisticIsVoiceEdit = (trimmedSelection != nil)

        let command = SayKeyCommand(
            id: cmdID,
            action: .start,
            contextBefore: contextBefore,
            selectedText: trimmedSelection,
            locale: preferredOnDeviceLocale,
            timestamp: now().timeIntervalSince1970
        )
        channel.writeCommand(command)
    }

    func stopDictation() {
        guard hasFullAccess, isHostAlive else { return }
        let cmdID = allocateCommandID()
        pendingCommandID = cmdID
        optimisticPhase = .processing
        let command = SayKeyCommand(
            id: cmdID,
            action: .stop,
            locale: preferredOnDeviceLocale,
            timestamp: now().timeIntervalSince1970
        )
        channel.writeCommand(command)
    }

    func cancelDictation() {
        recordingTurnActive = false
        recordingDocumentID = nil
        recordingSelectedText = nil
        recordingRawSelectedText = nil
        optimisticPhase = nil
        optimisticIsVoiceEdit = false

        guard hasFullAccess else { return }
        let cmdID = allocateCommandID()
        pendingCommandID = cmdID
        let command = SayKeyCommand(
            id: cmdID,
            action: .cancel,
            locale: preferredOnDeviceLocale,
            timestamp: now().timeIntervalSince1970
        )
        channel.writeCommand(command)
    }

    /// Reads the latest `state.json` from the container host and either auto-inserts at cursor
    /// (with 1-tap `Undo`) when still focused on the exact recording field, or surfaces a safe
    /// non-blind `Insert / Discard` recovery card if the field or selection changed (INV-03).
    func syncHostState() {
        guard hasFullAccess else {
            hostState = .off(engineBadge: voiceConfigManager.activeConfig.engine.shortBadge)
            clearDictationTransients()
            return
        }

        guard let latest = channel.readState() else {
            hostState = .off(engineBadge: voiceConfigManager.activeConfig.engine.shortBadge)
            return
        }

        hostState = latest

        if let pendingID = pendingCommandID, latest.commandID >= pendingID {
            pendingCommandID = nil
            optimisticPhase = nil
            optimisticIsVoiceEdit = false
        }

        if !latest.isAlive(at: now().timeIntervalSince1970) {
            pendingCommandID = nil
            optimisticPhase = nil
            optimisticIsVoiceEdit = false
        }

        if latest.phase == .failed {
            recordingTurnActive = false
            recordingDocumentID = nil
            recordingSelectedText = nil
            recordingRawSelectedText = nil
        }

        handleCompletedResultIfNeeded(from: latest)
    }

    @discardableResult
    func undoLastInsertion() -> Bool {
        guard let undo = lastUndoInsertion,
              hasFullAccess,
              !isSecureField,
              undo.documentID == proxy.documentIdentifier else {
            return false
        }

        lastUndoInsertion = nil
        for _ in 0..<undo.insertedCharacterCount {
            proxy.deleteBackward()
        }
        if let original = undo.replacedOriginalText, !original.isEmpty {
            insertChunked(original)
        }
        syncSelectionFromProxy()
        return true
    }

    @discardableResult
    func insertRecoveryTranscript() -> Bool {
        guard let recovery = recoveryTranscript,
              hasFullAccess,
              !isSecureField,
              !sessionState.isVisible,
              isKeyboardVisible,
              proxy.isReadyForInput else {
            return false
        }

        recoveryTranscript = nil
        insertChunked(recovery.text)
        channel.writeAck(resultID: recovery.resultID)
        lastConsumedResultID = max(lastConsumedResultID, recovery.resultID)
        lastUndoInsertion = KeyboardUndoInsertion(
            insertedCharacterCount: recovery.text.count,
            replacedOriginalText: nil,
            documentID: proxy.documentIdentifier,
            previewText: recovery.text
        )
        syncSelectionFromProxy()
        return true
    }

    func discardRecoveryTranscript() {
        if let recovery = recoveryTranscript {
            channel.writeAck(resultID: recovery.resultID)
            lastConsumedResultID = max(lastConsumedResultID, recovery.resultID)
        }
        recoveryTranscript = nil
    }

    private func handleCompletedResultIfNeeded(from state: SayKeyHostState) {
        guard state.phase == .done,
              let resultText = state.resultText,
              !resultText.isEmpty,
              state.resultID > lastConsumedResultID else {
            return
        }

        // Security hard guard (INV-04): never write voice results into password fields.
        guard !isSecureField else {
            lastConsumedResultID = state.resultID
            channel.writeAck(resultID: state.resultID)
            recordingTurnActive = false
            recordingDocumentID = nil
            recordingSelectedText = nil
            recordingRawSelectedText = nil
            return
        }

        let liveSelection = proxy.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectionMatchesForInsertion: Bool = {
            if state.isVoiceEdit {
                guard let expected = recordingSelectedText, !expected.isEmpty else { return false }
                return liveSelection == expected
            } else {
                return liveSelection?.isEmpty != false
            }
        }()

        let sameDocument = (recordingDocumentID == proxy.documentIdentifier)
        let canAutoInsert = isKeyboardVisible
            && proxy.isReadyForInput
            && hasFullAccess
            && !sessionState.isVisible
            && recordingTurnActive
            && sameDocument
            && selectionMatchesForInsertion

        let originalSelectedForUndo = state.isVoiceEdit ? (recordingRawSelectedText ?? recordingSelectedText) : nil
        recordingTurnActive = false
        recordingDocumentID = nil
        recordingSelectedText = nil
        recordingRawSelectedText = nil
        lastConsumedResultID = state.resultID

        if canAutoInsert {
            insertChunked(resultText)
            channel.writeAck(resultID: state.resultID)
            recoveryTranscript = nil
            lastUndoInsertion = KeyboardUndoInsertion(
                insertedCharacterCount: resultText.count,
                replacedOriginalText: originalSelectedForUndo,
                documentID: proxy.documentIdentifier,
                previewText: resultText
            )
            syncSelectionFromProxy()
        } else {
            // INV-03: Field changed, selection mutated, or keyboard was dismissed — NEVER blind-insert.
            recoveryTranscript = KeyboardRecoveryTranscript(
                resultID: state.resultID,
                text: resultText,
                engineBadge: state.engineBadge.isEmpty ? voiceEngineBadge : state.engineBadge
            )
        }
    }

    private func insertChunked(_ text: String) {
        for chunk in KeyboardTextChunker.chunks(for: text) {
            proxy.insertText(chunk)
        }
    }

    private func allocateCommandID() -> Int64 {
        let wallClockID = Int64(now().timeIntervalSince1970 * 1_000)
        let next = max(lastCommandID + 1, wallClockID)
        lastCommandID = next
        return next
    }

    private func clearDictationTransients() {
        recordingTurnActive = false
        recordingDocumentID = nil
        recordingSelectedText = nil
        recordingRawSelectedText = nil
        pendingCommandID = nil
        optimisticPhase = nil
        optimisticIsVoiceEdit = false
        recoveryTranscript = nil
        lastUndoInsertion = nil
    }

    private func startObservingHostIfNeeded() {
        stopObservingHost()
        guard hasFullAccess else { return }

        if enableDarwinObserver {
            stateObserver = DarwinSignalObserver(kind: .state) { [weak self] in
                self?.syncHostState()
            }
        }

        let interval = Self.pollIntervalSeconds
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.isKeyboardVisible else { return }
                self.syncHostState()
            }
        }
    }

    private func stopObservingHost() {
        stateObserver?.invalidate()
        stateObserver = nil
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - Basic Offline Typing (Always works even when Allow Full Access is OFF - INV-13)

    func typeText(_ text: String) {
        lastUndoInsertion = nil
        if sessionState.isVisible {
            session.dismiss()
        }
        proxy.insertText(text)
        syncSelectionFromProxy()
    }

    func backspace() {
        lastUndoInsertion = nil
        if sessionState.isVisible {
            session.dismiss()
        }
        proxy.deleteBackward()
        syncSelectionFromProxy()
    }

    // MARK: - Refine Flow

    func tapRefine() {
        lastUndoInsertion = nil
        syncSelectionFromProxy()
        guard let anchor = currentSelectionAnchor else { return }
        session.requestRefine(
            anchor: anchor,
            isSecureField: isSecureField,
            hasFullAccess: hasFullAccess
        )
    }

    func switchStyle(_ newStyle: RefineStyle) {
        syncSelectionFromProxy()
        _ = session.switchStyle(
            newStyle,
            currentAnchor: currentSelectionAnchor,
            hasFullAccess: hasFullAccess
        )
    }

    func approveExternalConsent() {
        syncSelectionFromProxy()
        _ = session.approveExternalConsentAndProceed(currentAnchor: currentSelectionAnchor)
    }

    func toggleDiff() {
        session.toggleDiff()
    }

    func retry() {
        syncSelectionFromProxy()
        _ = session.retry(currentAnchor: currentSelectionAnchor, hasFullAccess: hasFullAccess)
    }

    func cancel() {
        session.cancel()
        syncSelectionFromProxy()
    }

    /// Atomically verifies the host input's documentIdentifier, selectedText, and surrounding context hash
    /// match the captured snapshot before calling `proxy.insertText(revisedText)` to replace ONLY the selection.
    @discardableResult
    func confirmReplace() -> Bool {
        guard !proxy.isSecureTextEntryField else {
            session.cancel()
            return false
        }

        let liveAnchor = KeyboardSelectionSnapshotBuilder.currentAnchor(from: proxy)
        let prep = session.prepareReplacement(currentAnchor: liveAnchor)
        guard case .success(let revisedText) = prep else {
            return false
        }

        // Final safeguard: never blindly insert if selectedText disappeared right before write.
        guard let liveSelected = proxy.selectedText, !liveSelected.isEmpty else {
            session.notifySelectionChanged(currentAnchor: nil)
            return false
        }

        insertChunked(revisedText)
        session.didCompleteReplacement()
        syncSelectionFromProxy()
        return true
    }
}
