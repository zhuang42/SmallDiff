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

@MainActor
@Observable
final class KeyboardStateModel {
    private let drafts: VoiceDraftStore
    private var target: VoiceInsertionTarget?
    private(set) var availableDraft: VoiceDraft?
    private(set) var previewDraft: VoiceDraft?
    private let proxy: KeyboardDocumentProxy
    private let session: RefineSessionController
    private let configManager: ServiceConfigManager
    private let voiceConfigManager: VoiceConfigManager

    private(set) var inputMode: KeyboardInputMode
    private(set) var sessionState: RefineSessionState = .idle
    private(set) var activeStyle: RefineStyle = .minimal
    private(set) var currentSelectionAnchor: SelectionAnchor?
    private(set) var isSecureField: Bool = false
    var hasFullAccess: Bool
    var needsInputModeSwitchKey: Bool

    var canTapRefine: Bool {
        !isSecureField
            && currentSelectionAnchor != nil
            && !sessionState.isLoading
    }

    var activeModelName: String {
        configManager.activeConfig.modelName
    }

    var voiceEngineBadge: String {
        voiceConfigManager.activeConfig.engine.shortBadge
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
        drafts: VoiceDraftStore = .shared,
        initialInputMode: KeyboardInputMode? = nil
    ) {
        self.drafts = drafts
        self.proxy = proxy
        self.configManager = configManager
        self.voiceConfigManager = voiceConfigManager
        self.session = RefineSessionController(client: client, configManager: configManager)
        self.activeStyle = configManager.activeConfig.defaultStyle
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        // Voice-First by default when Full Access is ON; immediately falls back to offline QWERTY when Full Access is OFF.
        self.inputMode = initialInputMode ?? (hasFullAccess ? .voice : .qwerty)

        self.session.onStateChange = { [weak self] newState in
            self?.sessionState = newState
        }
        self.session.onStyleChange = { [weak self] newStyle in
            self?.activeStyle = newStyle
        }
        syncSelectionFromProxy()
    }

    func setInputMode(_ mode: KeyboardInputMode) {
        if mode == .qwerty {
            closeDraft()
        }
        inputMode = mode
        if mode == .voice {
            autoSurfaceDraftIfReady()
        }
    }

    func toggleInputMode() {
        setInputMode(inputMode == .voice ? .qwerty : .voice)
    }

    func refreshOnAppear(hasFullAccess: Bool, needsInputModeSwitchKey: Bool) {
        let accessChanged = self.hasFullAccess != hasFullAccess
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        if accessChanged && !hasFullAccess {
            inputMode = .qwerty
        }
        closeDraft()
        configManager.reloadFromStorage()
        voiceConfigManager.reloadFromStorage()
        if !sessionState.isVisible {
            activeStyle = configManager.activeConfig.defaultStyle
        }
        syncSelectionFromProxy()
        availableDraft = hasFullAccess ? drafts.pending() : nil
        if inputMode == .voice {
            autoSurfaceDraftIfReady()
        }
    }

    /// Called when Darwin notification signals the container app finished a voice transcription.
    func refreshPendingDraftFromNotification() {
        guard hasFullAccess else { return }
        voiceConfigManager.reloadFromStorage()
        availableDraft = drafts.pending()
        if inputMode == .voice && previewDraft == nil {
            autoSurfaceDraftIfReady()
        }
    }

    func syncSelectionFromProxy() {
        if let target, target != VoiceInsertionTarget(proxy) || !hasFullAccess {
            closeDraft()
        }
        isSecureField = proxy.isSecureTextEntryField
        let liveAnchor = KeyboardSelectionSnapshotBuilder.currentAnchor(from: proxy)
        currentSelectionAnchor = liveAnchor

        if sessionState.isVisible {
            session.notifySelectionChanged(currentAnchor: liveAnchor)
        }
    }

    /// Cancels any in-flight request and drops preview when user switches keyboard or dismisses it.
    func handleKeyboardDismissed() {
        closeDraft()
        availableDraft = nil
        session.dismiss()
    }

    var canPreviewDraft: Bool {
        hasFullAccess && !isSecureField && !sessionState.isVisible && availableDraft != nil
    }

    private func autoSurfaceDraftIfReady() {
        guard canPreviewDraft, VoiceInsertionTarget(proxy) != nil else { return }
        openDraft()
    }

    func openDraft() {
        guard canPreviewDraft, let destination = VoiceInsertionTarget(proxy) else { return }
        let current = drafts.pending()
        defer { availableDraft = current }
        guard let current, current == availableDraft else { return }
        target = destination
        previewDraft = current
    }

    func closeDraft() {
        target = nil
        previewDraft = nil
    }

    /// Permanently discards the currently previewed or available voice draft.
    func discardDraft() {
        let draftToRemove = previewDraft ?? availableDraft
        closeDraft()
        if let draftToRemove {
            _ = drafts.take(draftToRemove)
        }
        availableDraft = hasFullAccess ? drafts.pending() : nil
    }

    func expireDraft(_ id: UUID) {
        guard availableDraft?.id == id else { return }
        closeDraft()
        availableDraft = nil
        if hasFullAccess { _ = drafts.pending() }
    }

    @discardableResult
    func insertDraft() -> Bool {
        guard let draft = previewDraft, let destination = target else { return false }
        closeDraft()
        guard hasFullAccess, !sessionState.isVisible, destination == VoiceInsertionTarget(proxy),
              drafts.take(draft) else {
            availableDraft = hasFullAccess ? drafts.pending() : nil
            return false
        }
        availableDraft = nil
        guard destination == VoiceInsertionTarget(proxy) else { return false }
        proxy.insertText(draft.text)
        syncSelectionFromProxy()
        return true
    }

    // MARK: - Basic Offline Typing (Always works even when Allow Full Access is OFF - Guideline 4.4.1)

    func typeText(_ text: String) {
        closeDraft()
        if sessionState.isVisible {
            session.dismiss()
        }
        proxy.insertText(text)
        syncSelectionFromProxy()
    }

    func backspace() {
        closeDraft()
        if sessionState.isVisible {
            session.dismiss()
        }
        proxy.deleteBackward()
        syncSelectionFromProxy()
    }

    // MARK: - Refine Flow

    func tapRefine() {
        closeDraft()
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

        proxy.insertText(revisedText)
        session.didCompleteReplacement()
        syncSelectionFromProxy()
        return true
    }
}
