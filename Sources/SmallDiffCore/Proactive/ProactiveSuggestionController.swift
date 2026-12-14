import Foundation

public struct ProactiveSuggestion: Equatable, Sendable {
    public let anchor: SelectionAnchor
    public let outcome: RefineOutcome
    public let style: RefineStyle
    public let trigger: ProactiveTriggerKind

    public init(
        anchor: SelectionAnchor,
        outcome: RefineOutcome,
        style: RefineStyle,
        trigger: ProactiveTriggerKind
    ) {
        self.anchor = anchor
        self.outcome = outcome
        self.style = style
        self.trigger = trigger
    }

    public var revisedText: String? {
        if case .refined(_, let revised, _) = outcome {
            return revised
        }
        return nil
    }
}

public enum ProactiveState: Equatable, Sendable {
    case idle
    case ready(ProactiveSuggestion)

    public var readySuggestion: ProactiveSuggestion? {
        if case .ready(let suggestion) = self { return suggestion }
        return nil
    }

    public var isVisible: Bool {
        readySuggestion != nil
    }
}

/// Silent-unless-helpful background suggestion controller for macOS Proactive mode.
/// Guarantees:
/// - NEVER exposes loading spinners or "Looks good" notifications to the UI.
/// - Runs strictly on-device (appleOnDevice or loopback Ollama) with single-flight generation fencing.
/// - Dismisses immediately on any keystroke (`notifyUserTyped()`), selection, or app switch.
/// - Deduplicates checked/ignored sentences using one-way hashes only (zero raw user text persisted or cached).
@MainActor
public final class ProactiveSuggestionController {
    public private(set) var state: ProactiveState = .idle {
        didSet {
            if oldValue != state {
                onStateChange?(state)
            }
        }
    }

    public var onStateChange: ((ProactiveState) -> Void)?

    private let client: RefineServiceClient
    private let configManager: ServiceConfigManager
    private let autoFadeSeconds: TimeInterval

    private var activeRequestID: UUID?
    private var inFlightTask: Task<Void, Never>?
    private var autoFadeTask: Task<Void, Never>?

    /// Bounded FIFO set of one-way hashes `(sourceID | style | sentenceDigest)` already evaluated or dismissed.
    /// Stores hashes ONLY — never retains raw user sentences in memory.
    private var seenDigestsOrder: [String] = []
    private var seenDigestsSet: Set<String> = []
    private let maxCachedDigests = 128

    public init(
        client: RefineServiceClient,
        configManager: ServiceConfigManager,
        autoFadeSeconds: TimeInterval = ProactiveTimings.chipAutoFadeSeconds
    ) {
        self.client = client
        self.configManager = configManager
        self.autoFadeSeconds = autoFadeSeconds
    }

    /// Evaluates a read-only candidate sentence after a typing pause.
    /// Returns `true` if a silent background inference was launched.
    @discardableResult
    public func evaluateCandidate(
        anchor: SelectionAnchor,
        bundleIdentifier: String?,
        isSecureField: Bool,
        isLowPowerMode: Bool,
        elapsedIdleMs: Int
    ) -> Bool {
        guard !isSecureField else {
            cancelAndClear()
            return false
        }

        configManager.reloadFromStorage()
        let config = configManager.activeConfig
        guard config.proactiveEnabled, config.supportsOnDeviceProactive else {
            cancelAndClear()
            return false
        }

        let prefilter = ProactivePrefilter.evaluate(
            sentence: anchor.selectedText,
            bundleIdentifier: bundleIdentifier,
            isLocalEndpoint: config.supportsOnDeviceProactive,
            isLowPowerMode: isLowPowerMode,
            elapsedIdleMs: elapsedIdleMs
        )
        guard case .eligible(let trigger) = prefilter else {
            return false
        }

        let style = config.defaultStyle
        let dedupeKey = makeDedupeKey(anchor: anchor, style: style)
        if seenDigestsSet.contains(dedupeKey) {
            return false
        }

        // Single-flight: cancel any outdated proactive inference before launching the new one.
        invalidateInFlight()
        cancelAutoFade()

        let requestID = UUID()
        activeRequestID = requestID
        let apiKey = configManager.readAPIKey()

        inFlightTask = Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await self.client.refine(
                    selectedText: anchor.selectedText,
                    style: style,
                    config: config,
                    apiKey: apiKey
                )
                guard !Task.isCancelled, self.activeRequestID == requestID else { return }
                self.activeRequestID = nil
                self.inFlightTask = nil

                switch outcome {
                case .looksGood:
                    self.rememberDigest(dedupeKey)
                    self.state = .idle

                case .refined(let original, let revised, _):
                    self.rememberDigest(dedupeKey)
                    guard ProactiveSignificanceFilter.isWorthSurfacing(original: original, revised: revised) else {
                        self.state = .idle
                        return
                    }
                    let suggestion = ProactiveSuggestion(
                        anchor: anchor,
                        outcome: outcome,
                        style: style,
                        trigger: trigger
                    )
                    self.state = .ready(suggestion)
                    self.scheduleAutoFade(for: requestID)
                }
            } catch {
                guard self.activeRequestID == requestID else { return }
                self.activeRequestID = nil
                self.inFlightTask = nil
                // Proactive fails silently — never interrupts the user with background error popups.
            }
        }

        return true
    }

    /// Called immediately on any keystroke so active proactive chips vanish in <50ms without stealing focus.
    public func notifyUserTyped() {
        cancelAndClear()
    }

    /// Called on app switch, mouse selection, or when Passive mode takes over.
    public func notifyContextChanged() {
        cancelAndClear()
    }

    /// Explicit user dismissal (`×` on the chip). Records the sentence hash so we never re-suggest it.
    public func dismissCurrentSuggestion() {
        if case .ready(let suggestion) = state {
            rememberDigest(makeDedupeKey(anchor: suggestion.anchor, style: suggestion.style))
        }
        cancelAndClear()
    }

    /// Consumes and clears the ready suggestion when the user clicks the chip or presses `⌥⇧R`.
    public func consumeReadySuggestion() -> ProactiveSuggestion? {
        guard case .ready(let suggestion) = state else {
            return nil
        }
        cancelAutoFade()
        state = .idle
        return suggestion
    }

    /// Records the one-way hash of an accepted revision so Proactive never re-analyzes text SmallDiff just inserted.
    public func rememberAcceptedRevision(sourceID: String, revisedText: String, style: RefineStyle) {
        let syntheticAnchor = SelectionAnchor(sourceID: sourceID, selectedText: revisedText)
        rememberDigest(makeDedupeKey(anchor: syntheticAnchor, style: style))
    }

    public func resetHistory() {
        cancelAndClear()
        seenDigestsOrder.removeAll()
        seenDigestsSet.removeAll()
    }

    // MARK: - Private

    private func cancelAndClear() {
        invalidateInFlight()
        cancelAutoFade()
        state = .idle
    }

    private func invalidateInFlight() {
        activeRequestID = nil
        inFlightTask?.cancel()
        inFlightTask = nil
    }

    private func cancelAutoFade() {
        autoFadeTask?.cancel()
        autoFadeTask = nil
    }

    private func scheduleAutoFade(for generationID: UUID) {
        cancelAutoFade()
        guard autoFadeSeconds > 0 else { return }
        let nanos = UInt64(autoFadeSeconds * 1_000_000_000)
        autoFadeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            if self.state.isVisible {
                self.state = .idle
            }
        }
    }

    private func makeDedupeKey(anchor: SelectionAnchor, style: RefineStyle) -> String {
        let normalizedSentence = anchor.selectedText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let sentenceHash = SelectionAnchor.localDigest(normalizedSentence) ?? ""
        return "\(anchor.sourceID)|\(style.rawValue)|\(sentenceHash)"
    }

    private func rememberDigest(_ key: String) {
        guard !seenDigestsSet.contains(key) else { return }
        seenDigestsSet.insert(key)
        seenDigestsOrder.append(key)
        if seenDigestsOrder.count > maxCachedDigests {
            let evicted = seenDigestsOrder.removeFirst()
            seenDigestsSet.remove(evicted)
        }
    }
}
