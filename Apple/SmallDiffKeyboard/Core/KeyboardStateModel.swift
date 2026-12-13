import Foundation
import Observation
import SmallDiffCore

@MainActor
@Observable
final class KeyboardStateModel {
    private let proxy: KeyboardDocumentProxy
    private let session: RefineSessionController
    private let configManager: ServiceConfigManager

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

    init(
        proxy: KeyboardDocumentProxy,
        configManager: ServiceConfigManager,
        client: RefineServiceClient = LLMClient(),
        hasFullAccess: Bool,
        needsInputModeSwitchKey: Bool
    ) {
        self.proxy = proxy
        self.configManager = configManager
        self.session = RefineSessionController(client: client, configManager: configManager)
        self.activeStyle = configManager.activeConfig.defaultStyle
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey

        self.session.onStateChange = { [weak self] newState in
            self?.sessionState = newState
        }
        self.session.onStyleChange = { [weak self] newStyle in
            self?.activeStyle = newStyle
        }
        syncSelectionFromProxy()
    }

    func refreshOnAppear(hasFullAccess: Bool, needsInputModeSwitchKey: Bool) {
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        configManager.reloadFromStorage()
        if !sessionState.isVisible {
            activeStyle = configManager.activeConfig.defaultStyle
        }
        syncSelectionFromProxy()
    }

    func syncSelectionFromProxy() {
        isSecureField = proxy.isSecureTextEntryField
        let liveAnchor = KeyboardSelectionSnapshotBuilder.currentAnchor(from: proxy)
        currentSelectionAnchor = liveAnchor

        if sessionState.isVisible {
            session.notifySelectionChanged(currentAnchor: liveAnchor)
        }
    }

    /// Cancels any in-flight request and drops preview when user switches keyboard or dismisses it.
    func handleKeyboardDismissed() {
        session.dismiss()
    }

    // MARK: - Basic Offline Typing (Always works even when Allow Full Access is OFF - Guideline 4.4.1)

    func typeText(_ text: String) {
        if sessionState.isVisible {
            session.dismiss()
        }
        proxy.insertText(text)
        syncSelectionFromProxy()
    }

    func backspace() {
        if sessionState.isVisible {
            session.dismiss()
        }
        proxy.deleteBackward()
        syncSelectionFromProxy()
    }

    // MARK: - Refine Flow

    func tapRefine() {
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
