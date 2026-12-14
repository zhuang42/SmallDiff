import Foundation

public enum RefineSessionState: Equatable, Sendable {
    case idle
    case awaitingExternalConsent(destination: String, originKey: String, anchor: SelectionAnchor)
    case loading(anchor: SelectionAnchor, requestID: UUID)
    case preview(anchor: SelectionAnchor, outcome: RefineOutcome, showDiff: Bool, isSelectionStale: Bool)
    case error(anchor: SelectionAnchor, error: RefineError, isSelectionStale: Bool)

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var isVisible: Bool {
        if case .idle = self { return false }
        return true
    }

    public var capturedAnchor: SelectionAnchor? {
        switch self {
        case .idle:
            return nil
        case .awaitingExternalConsent(_, _, let anchor),
             .loading(let anchor, _),
             .preview(let anchor, _, _, _),
             .error(let anchor, _, _):
            return anchor
        }
    }

    public var canReplace: Bool {
        if case .preview(_, let outcome, _, let isStale) = self {
            return outcome.hasChanges && !isStale
        }
        return false
    }
}

/// Shared cross-platform session state machine guaranteeing:
/// - Single-flight requests (no duplicate submissions while loading)
/// - Cancellable requests and strict generation-ID filtering so late responses never pop up or write
/// - Password field blocking and empty-selection blocking
/// - First-time external endpoint consent before any payload leaves the device
/// - Selection/field staleness detection preventing blind replacement
@MainActor
public final class RefineSessionController {
    public private(set) var state: RefineSessionState = .idle {
        didSet {
            if oldValue != state {
                onStateChange?(state)
            }
        }
    }

    public private(set) var activeStyle: RefineStyle {
        didSet {
            if oldValue != activeStyle {
                onStyleChange?(activeStyle)
            }
        }
    }

    public var onStateChange: ((RefineSessionState) -> Void)?
    public var onStyleChange: ((RefineStyle) -> Void)?

    private let client: RefineServiceClient
    private let configManager: ServiceConfigManager
    private var activeRequestID: UUID?
    private var inFlightTask: Task<Void, Never>?
    private var selectionBecameStaleDuringLoad: Bool = false
    /// INV-01: Inline word diff is visible by default on every new preview (SmallDiff's signature surface),
    /// preserved across Minimal<->Native switches within a session, and reset to `true` when dismissed.
    private var preferredShowDiff: Bool = true

    public init(client: RefineServiceClient, configManager: ServiceConfigManager) {
        self.client = client
        self.configManager = configManager
        self.activeStyle = configManager.activeConfig.defaultStyle
    }

    /// Triggers refinement for an explicitly selected text anchor.
    /// Returns `true` if a flow (consent prompt or network request) was started.
    @discardableResult
    public func requestRefine(
        anchor: SelectionAnchor,
        isSecureField: Bool,
        hasFullAccess: Bool = true,
        style: RefineStyle? = nil
    ) -> Bool {
        // Never allow duplicate submission while a request is already in flight.
        if state.isLoading {
            return false
        }

        // Never send requests from password/secure fields.
        if isSecureField {
            return false
        }

        // Never process empty selections or full document text.
        guard !anchor.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        configManager.reloadFromStorage()
        let config = configManager.activeConfig
        let resolvedStyle = style ?? config.defaultStyle
        activeStyle = resolvedStyle
        preferredShowDiff = true

        // iOS custom keyboard requires Allow Full Access for networking.
        if !hasFullAccess {
            state = .error(anchor: anchor, error: .fullAccessRequired, isSelectionStale: false)
            return true
        }

        validateAndStartOrConsent(anchor: anchor, config: config, style: resolvedStyle, initiallyStale: false)
        return true
    }

    /// Promotes a pre-computed on-device Proactive or Single-Pass Voice Edit result directly into
    /// the standard preview state with 0ms wait and inline word diff visible by default (INV-01).
    @discardableResult
    public func presentPrecomputed(
        anchor: SelectionAnchor,
        outcome: RefineOutcome,
        style: RefineStyle,
        isSecureField: Bool
    ) -> Bool {
        guard !isSecureField,
              !anchor.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        invalidateInFlight()
        activeStyle = style
        preferredShowDiff = true
        state = .preview(anchor: anchor, outcome: outcome, showDiff: true, isSelectionStale: false)
        return true
    }

    /// Switches between `Minimal` and `Native` on the active session and re-refines the same anchor.
    /// Cancels any previous in-flight generation so stale responses cannot overwrite the new style.
    @discardableResult
    public func switchStyle(
        _ newStyle: RefineStyle,
        currentAnchor: SelectionAnchor?,
        hasFullAccess: Bool = true
    ) -> Bool {
        guard activeStyle != newStyle else {
            return false
        }

        switch state {
        case .idle:
            activeStyle = newStyle
            return false
        case .awaitingExternalConsent:
            activeStyle = newStyle
            return true
        case .loading(let anchor, _):
            let wasStale = selectionBecameStaleDuringLoad || (currentAnchor != anchor)
            activeStyle = newStyle
            guard hasFullAccess else {
                invalidateInFlight()
                state = .error(anchor: anchor, error: .fullAccessRequired, isSelectionStale: wasStale)
                return true
            }
            configManager.reloadFromStorage()
            validateAndStartOrConsent(anchor: anchor, config: configManager.activeConfig, style: newStyle, initiallyStale: wasStale)
            return true
        case .preview(let anchor, _, _, let isStale),
             .error(let anchor, _, let isStale):
            let wasStale = isStale || (currentAnchor != anchor)
            activeStyle = newStyle
            guard hasFullAccess else {
                invalidateInFlight()
                state = .error(anchor: anchor, error: .fullAccessRequired, isSelectionStale: wasStale)
                return true
            }
            configManager.reloadFromStorage()
            validateAndStartOrConsent(anchor: anchor, config: configManager.activeConfig, style: newStyle, initiallyStale: wasStale)
            return true
        }
    }

    /// Confirms sending to an external service for the first time and starts refinement
    /// only if the selection is still valid.
    @discardableResult
    public func approveExternalConsentAndProceed(currentAnchor: SelectionAnchor?) -> Bool {
        guard case .awaitingExternalConsent(_, let originKey, let anchor) = state else {
            return false
        }
        guard currentAnchor == anchor else {
            state = .error(anchor: anchor, error: .emptySelection, isSelectionStale: true)
            return false
        }

        configManager.recordConsent(forOrigin: originKey)
        configManager.reloadFromStorage()
        startRequest(anchor: anchor, config: configManager.activeConfig, style: activeStyle)
        return true
    }

    public func toggleDiff() {
        guard case .preview(let anchor, let outcome, let showDiff, let isStale) = state,
              outcome.hasChanges else {
            return
        }
        let next = !showDiff
        preferredShowDiff = next
        state = .preview(anchor: anchor, outcome: outcome, showDiff: next, isSelectionStale: isStale)
    }

    /// Retries a retryable failure while keeping the captured anchor intact.
    @discardableResult
    public func retry(currentAnchor: SelectionAnchor?, hasFullAccess: Bool = true) -> Bool {
        guard case .error(let anchor, let error, let isStale) = state,
              error.isRetryable else {
            return false
        }
        guard !isStale, currentAnchor == anchor else {
            state = .error(anchor: anchor, error: error, isSelectionStale: true)
            return false
        }
        guard hasFullAccess else {
            state = .error(anchor: anchor, error: .fullAccessRequired, isSelectionStale: false)
            return false
        }
        configManager.reloadFromStorage()
        validateAndStartOrConsent(anchor: anchor, config: configManager.activeConfig, style: activeStyle, initiallyStale: false)
        return true
    }

    private func validateAndStartOrConsent(
        anchor: SelectionAnchor,
        config: ServiceConfig,
        style: RefineStyle,
        initiallyStale: Bool
    ) {
        if config.provider.requiresNetworkEndpoint {
            let url: URL
            do {
                url = try config.validatedURL()
            } catch let error as RefineError {
                invalidateInFlight()
                state = .error(anchor: anchor, error: error, isSelectionStale: initiallyStale)
                return
            } catch {
                invalidateInFlight()
                state = .error(anchor: anchor, error: .invalidConfiguration(error.localizedDescription), isSelectionStale: initiallyStale)
                return
            }

            if EndpointTrust.requiresExternalConsent(for: url),
               let originKey = EndpointTrust.normalizedOrigin(for: url),
               !configManager.hasConsented(toOrigin: originKey) {
                invalidateInFlight()
                state = .awaitingExternalConsent(
                    destination: config.displayDestination,
                    originKey: originKey,
                    anchor: anchor
                )
                return
            }
        }

        startRequest(anchor: anchor, config: config, style: style, initiallyStale: initiallyStale)
    }

    /// Cancels any in-flight request and closes the preview/session immediately.
    /// Guarantees late responses cannot re-open UI or write text.
    public func cancel() {
        invalidateInFlight()
        preferredShowDiff = true
        state = .idle
    }

    /// Called when preview panel closes, app switches away, or iOS keyboard disappears.
    public func dismiss() {
        invalidateInFlight()
        preferredShowDiff = true
        state = .idle
    }

    /// Called whenever the host field, selection range, or text changes.
    public func notifySelectionChanged(currentAnchor: SelectionAnchor?) {
        guard let captured = state.capturedAnchor else { return }
        if currentAnchor == captured {
            return
        }

        switch state {
        case .idle:
            break
        case .awaitingExternalConsent:
            state = .idle
        case .loading:
            selectionBecameStaleDuringLoad = true
        case .preview(let anchor, let outcome, let showDiff, _):
            state = .preview(anchor: anchor, outcome: outcome, showDiff: showDiff, isSelectionStale: true)
        case .error(let anchor, let error, _):
            state = .error(anchor: anchor, error: error, isSelectionStale: true)
        }
    }

    /// Atomic pre-flight gate before the platform writes the refined text.
    /// Rejects replacement unless the live selection anchor matches the captured anchor 100%.
    public func prepareReplacement(currentAnchor: SelectionAnchor?) -> Result<String, ReplacementRejection> {
        guard case .preview(let anchor, let outcome, let showDiff, let isStale) = state else {
            return .failure(.notReady)
        }
        guard case .refined(_, let revised, _) = outcome else {
            return .failure(.noChanges)
        }
        guard !isStale, let currentAnchor, currentAnchor == anchor else {
            state = .preview(anchor: anchor, outcome: outcome, showDiff: showDiff, isSelectionStale: true)
            return .failure(.selectionChanged)
        }
        return .success(revised)
    }

    public func didCompleteReplacement() {
        invalidateInFlight()
        preferredShowDiff = true
        state = .idle
    }

    // MARK: - Private

    private func startRequest(
        anchor: SelectionAnchor,
        config: ServiceConfig,
        style: RefineStyle,
        initiallyStale: Bool = false
    ) {
        invalidateInFlight()
        let requestID = UUID()
        activeRequestID = requestID
        selectionBecameStaleDuringLoad = initiallyStale
        state = .loading(anchor: anchor, requestID: requestID)

        let apiKey = configManager.effectiveAPIKey(for: config)
        let client = self.client

        inFlightTask = Task { [weak self] in
            do {
                let outcome = try await client.refine(
                    selectedText: anchor.selectedText,
                    style: style,
                    config: config,
                    apiKey: apiKey
                )
                await MainActor.run {
                    guard let self, self.activeRequestID == requestID else { return }
                    self.activeRequestID = nil
                    self.inFlightTask = nil
                    self.state = .preview(
                        anchor: anchor,
                        outcome: outcome,
                        showDiff: self.preferredShowDiff,
                        isSelectionStale: self.selectionBecameStaleDuringLoad
                    )
                }
            } catch let error as RefineError {
                await MainActor.run {
                    guard let self, self.activeRequestID == requestID else { return }
                    self.activeRequestID = nil
                    self.inFlightTask = nil
                    if error == .cancelled {
                        self.state = .idle
                    } else {
                        self.state = .error(
                            anchor: anchor,
                            error: error,
                            isSelectionStale: self.selectionBecameStaleDuringLoad
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.activeRequestID == requestID else { return }
                    self.activeRequestID = nil
                    self.inFlightTask = nil
                    self.state = .error(
                        anchor: anchor,
                        error: .networkUnavailable(error.localizedDescription),
                        isSelectionStale: self.selectionBecameStaleDuringLoad
                    )
                }
            }
        }
    }

    private func invalidateInFlight() {
        activeRequestID = nil
        selectionBecameStaleDuringLoad = false
        inFlightTask?.cancel()
        inFlightTask = nil
    }
}
