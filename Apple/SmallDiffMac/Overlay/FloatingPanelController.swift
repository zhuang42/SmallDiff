import AppKit
import AVFoundation
import Carbon.HIToolbox
import SwiftUI
import SmallDiffCore

private final class NonActivatingPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Ensures SwiftUI buttons inside a non-activating floating panel respond on the very first click
/// without stealing focus from the host app (TextEdit, Chrome, Notes, etc.).
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

private struct StatusToastHUDView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            SmallDiffMarkView(size: 13)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.20), radius: 10, x: 0, y: 4)
        .padding(10)
    }
}

private struct PreviewKeyPolicy {
    var allowEnter: Bool = false
    var allowEscape: Bool = false
    var allowToggleDiff: Bool = false
    var allowToggleStyle: Bool = false
}

/// Intercepts bare Return, Escape, D (Diff), and N (Native/Minimal toggle) ONLY while the SmallDiff preview panel
/// is visible and active for the captured host application & fresh selection.
/// Never intercepts when selection is stale, when Shift/Cmd/Ctrl/Option is held, or after switching apps.
private final class PreviewKeyInterceptor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let policyLock = NSLock()
    private var policy = PreviewKeyPolicy()
    private let onEnter: () -> Void
    private let onEscape: () -> Void
    private let onToggleDiff: () -> Void
    private let onToggleStyle: () -> Void

    init(
        onEnter: @escaping () -> Void,
        onEscape: @escaping () -> Void,
        onToggleDiff: @escaping () -> Void,
        onToggleStyle: @escaping () -> Void
    ) {
        self.onEnter = onEnter
        self.onEscape = onEscape
        self.onToggleDiff = onToggleDiff
        self.onToggleStyle = onToggleStyle
    }

    deinit {
        stop()
    }

    func updatePolicy(_ newPolicy: PreviewKeyPolicy) {
        policyLock.lock()
        policy = newPolicy
        policyLock.unlock()
    }

    private func currentPolicy() -> PreviewKeyPolicy {
        policyLock.lock()
        defer { policyLock.unlock() }
        return policy
    }

    func start() {
        guard eventTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<PreviewKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = interceptor.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            guard type == .keyDown else {
                return Unmanaged.passUnretained(event)
            }

            let flags = event.flags
            let disallowedModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            if !flags.intersection(disallowedModifiers).isEmpty {
                return Unmanaged.passUnretained(event)
            }

            let policy = interceptor.currentPolicy()
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))

            if keyCode == kVK_Escape, policy.allowEscape {
                DispatchQueue.main.async { interceptor.onEscape() }
                return nil
            }
            if (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter), policy.allowEnter {
                DispatchQueue.main.async { interceptor.onEnter() }
                return nil
            }

            // Use layout-aware Unicode character matching so D/N work accurately on QWERTY, Dvorak, and Colemak.
            var unicodeChars = [UniChar](repeating: 0, count: 4)
            var actualLength: Int = 0
            event.keyboardGetUnicodeString(
                maxStringLength: unicodeChars.count,
                actualStringLength: &actualLength,
                unicodeString: &unicodeChars
            )
            if actualLength == 1, let scalar = UnicodeScalar(unicodeChars[0]) {
                let char = Character(scalar).lowercased()
                if char == "d", policy.allowToggleDiff {
                    DispatchQueue.main.async { interceptor.onToggleDiff() }
                    return nil
                }
                if char == "n", policy.allowToggleStyle {
                    DispatchQueue.main.async { interceptor.onToggleStyle() }
                    return nil
                }
            }

            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }
}

enum PopoverVerticalPlacement: Equatable {
    case belowAnchor
    case aboveAnchor
}

struct PopoverAnchorSession: Equatable {
    let anchorRect: CGRect
    let visibleFrame: CGRect
    let placement: PopoverVerticalPlacement
    let pinnedX: CGFloat
    /// When `placement == .belowAnchor`, pinned TOP edge (`maxY`) of the panel.
    /// When `placement == .aboveAnchor`, pinned BOTTOM edge (`minY`) of the panel.
    let pinnedEdgeY: CGFloat
}

enum FloatingPanelGeometry {
    static let anchorGap: CGFloat = 6
    static let screenMargin: CGFloat = 8

    static func makePopoverSession(
        selectionBounds: CGRect?,
        fallbackMouseLocation: CGPoint,
        initialSize: CGSize,
        visibleFrame: CGRect
    ) -> PopoverAnchorSession {
        let anchorRect = selectionBounds
            ?? CGRect(x: fallbackMouseLocation.x, y: fallbackMouseLocation.y, width: 1, height: 1)

        let spaceBelow = anchorRect.minY - anchorGap - (visibleFrame.minY + screenMargin)
        let spaceAbove = (visibleFrame.maxY - screenMargin) - (anchorRect.maxY + anchorGap)
        let placement: PopoverVerticalPlacement = (spaceBelow >= initialSize.height || spaceBelow >= spaceAbove)
            ? .belowAnchor
            : .aboveAnchor

        let maxX = max(visibleFrame.minX + screenMargin, visibleFrame.maxX - initialSize.width - screenMargin)
        let pinnedX = clamp(anchorRect.minX, min: visibleFrame.minX + screenMargin, max: maxX)

        let pinnedEdgeY: CGFloat
        switch placement {
        case .belowAnchor:
            let idealTop = anchorRect.minY - anchorGap
            let minTop = visibleFrame.minY + screenMargin + initialSize.height
            let maxTop = visibleFrame.maxY - screenMargin
            pinnedEdgeY = clamp(idealTop, min: min(minTop, maxTop), max: maxTop)
        case .aboveAnchor:
            let idealBottom = anchorRect.maxY + anchorGap
            let minBottom = visibleFrame.minY + screenMargin
            let maxBottom = max(minBottom, visibleFrame.maxY - screenMargin - initialSize.height)
            pinnedEdgeY = clamp(idealBottom, min: minBottom, max: maxBottom)
        }

        return PopoverAnchorSession(
            anchorRect: anchorRect,
            visibleFrame: visibleFrame,
            placement: placement,
            pinnedX: pinnedX,
            pinnedEdgeY: pinnedEdgeY
        )
    }

    static func origin(for size: CGSize, in session: PopoverAnchorSession) -> CGPoint {
        let visible = session.visibleFrame
        let maxX = max(visible.minX + screenMargin, visible.maxX - size.width - screenMargin)
        let x = clamp(session.pinnedX, min: visible.minX + screenMargin, max: maxX)

        let rawY: CGFloat
        switch session.placement {
        case .belowAnchor:
            // Pin the top edge (maxY) so the header bar stays rock-solid under the cursor if height changes.
            rawY = session.pinnedEdgeY - size.height
        case .aboveAnchor:
            // Pin the bottom edge (minY) right above the selection.
            rawY = session.pinnedEdgeY
        }

        let minY = visible.minY + screenMargin
        let maxY = max(minY, visible.maxY - size.height - screenMargin)
        let y = clamp(rawY, min: minY, max: maxY)
        return CGPoint(x: x, y: y)
    }

    /// Computes a pinned anchor session for the SayKey Voice HUD anchored to the focused input box,
    /// caret, or focused window — NEVER chasing `NSEvent.mouseLocation`.
    /// Prefers floating directly ABOVE the input box (centered horizontally over wide input bars)
    /// so typed text and bottom composer toolbars remain unobstructed while captions grow upward.
    static func makeVoiceHUDSession(
        inputBounds: CGRect?,
        isWindowFallback: Bool,
        initialSize: CGSize,
        visibleFrame: CGRect
    ) -> PopoverAnchorSession {
        let maxX = max(visibleFrame.minX + screenMargin, visibleFrame.maxX - initialSize.width - screenMargin)

        if let bounds = inputBounds, !isWindowFallback {
            let spaceAbove = (visibleFrame.maxY - screenMargin) - (bounds.maxY + anchorGap)
            let spaceBelow = bounds.minY - anchorGap - (visibleFrame.minY + screenMargin)
            let placement: PopoverVerticalPlacement = (spaceAbove >= initialSize.height || spaceAbove >= spaceBelow)
                ? .aboveAnchor
                : .belowAnchor

            // Center over input boxes/selections; left-align gently for thin caret rects.
            let desiredX: CGFloat = bounds.width >= 48
                ? (bounds.midX - initialSize.width / 2)
                : bounds.minX
            let pinnedX = clamp(desiredX, min: visibleFrame.minX + screenMargin, max: maxX)

            let pinnedEdgeY: CGFloat
            switch placement {
            case .aboveAnchor:
                let idealBottom = bounds.maxY + anchorGap
                let minBottom = visibleFrame.minY + screenMargin
                let maxBottom = max(minBottom, visibleFrame.maxY - screenMargin - initialSize.height)
                pinnedEdgeY = clamp(idealBottom, min: minBottom, max: maxBottom)
            case .belowAnchor:
                let idealTop = bounds.minY - anchorGap
                let minTop = visibleFrame.minY + screenMargin + initialSize.height
                let maxTop = visibleFrame.maxY - screenMargin
                pinnedEdgeY = clamp(idealTop, min: min(minTop, maxTop), max: maxTop)
            }

            return PopoverAnchorSession(
                anchorRect: bounds,
                visibleFrame: visibleFrame,
                placement: placement,
                pinnedX: pinnedX,
                pinnedEdgeY: pinnedEdgeY
            )
        }

        // Focused window (or screen) fallback: anchor cleanly at bottom-center above the bottom edge.
        let container = inputBounds ?? visibleFrame
        let pinnedX = clamp(container.midX - initialSize.width / 2, min: visibleFrame.minX + screenMargin, max: maxX)
        let minBottom = visibleFrame.minY + screenMargin
        let maxBottom = max(minBottom, visibleFrame.maxY - screenMargin - initialSize.height)
        let idealBottom = container.minY + min(96, max(24, container.height * 0.14))
        let pinnedEdgeY = clamp(idealBottom, min: minBottom, max: maxBottom)

        return PopoverAnchorSession(
            anchorRect: container,
            visibleFrame: visibleFrame,
            placement: .aboveAnchor,
            pinnedX: pinnedX,
            pinnedEdgeY: pinnedEdgeY
        )
    }

    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), upper)
    }
}

@MainActor
final class FloatingPanelController {
    private let session: RefineSessionController
    private let proactiveController: ProactiveSuggestionController?
    private let monitor: AXSelectionMonitor
    private let replacer: MacTextReplacer
    private let voiceConfigManager: VoiceConfigManager?
    private let voiceRecorder: MacVoiceRecorder?
    private let activeModelLabelProvider: () -> String
    private let isProactiveEnabledProvider: () -> Bool
    private let onOpenVoiceSettings: () -> Void

    private var pillPanel: NonActivatingPanel?
    private var pillHostingView: FirstMouseHostingView<RefinePillView>?
    private var proactiveChipPanel: NonActivatingPanel?
    private var proactiveChipHostingView: FirstMouseHostingView<ProactiveChipView>?
    private var previewPanel: NonActivatingPanel?
    private var previewHostingView: FirstMouseHostingView<PreviewPopoverView>?
    private var voiceHUDPanel: NonActivatingPanel?
    private var voiceHUDHostingView: FirstMouseHostingView<VoiceHUDView>?
    private var toastPanel: NonActivatingPanel?
    private var toastHideWorkItem: DispatchWorkItem?
    private var keyInterceptor: PreviewKeyInterceptor?
    private var appSwitchObserver: NSObjectProtocol?

    private var latestSnapshot: MacSelectionSnapshot?
    private var capturedSnapshot: MacSelectionSnapshot?
    private var capturedVoiceSnapshot: MacSelectionSnapshot?
    private var capturedVoicePID: pid_t?
    private var capturedVoiceVocabularyContext: VocabularyContext = VocabularyContext()
    private var capturedVoiceAnchorBounds: CGRect?
    private var capturedVoiceAnchorIsWindowFallback: Bool = false
    private var activeVoiceHUDAnchorSession: PopoverAnchorSession?
    private var voiceTriggeredByHold: Bool = false
    private var activePopoverAnchorSession: PopoverAnchorSession?
    private var lastPillAnchorRect: CGRect?
    private var postDictationLearnWorkItems: [DispatchWorkItem] = []

    // Proactive pause tracking (timing metadata only — zero keylogging)
    private var keystrokeGeneration: UInt64 = 0
    private var lastDeletionTimestamp: Date?
    private var suppressProactiveUntil: Date?
    private var sentenceEndTimer: DispatchWorkItem?
    private var idlePauseTimer: DispatchWorkItem?
    private var activeProactiveCandidate: MacProactiveCandidate?

    init(
        session: RefineSessionController,
        proactiveController: ProactiveSuggestionController? = nil,
        monitor: AXSelectionMonitor,
        replacer: MacTextReplacer = MacTextReplacer(),
        voiceConfigManager: VoiceConfigManager? = nil,
        voiceRecorder: MacVoiceRecorder? = nil,
        activeModelLabelProvider: @escaping () -> String = { "" },
        isProactiveEnabledProvider: @escaping () -> Bool = { false },
        onOpenVoiceSettings: @escaping () -> Void = {}
    ) {
        self.session = session
        self.proactiveController = proactiveController
        self.monitor = monitor
        self.replacer = replacer
        self.voiceConfigManager = voiceConfigManager
        self.voiceRecorder = voiceRecorder
        self.activeModelLabelProvider = activeModelLabelProvider
        self.isProactiveEnabledProvider = isProactiveEnabledProvider
        self.onOpenVoiceSettings = onOpenVoiceSettings

        self.session.onStateChange = { [weak self] newState in
            self?.handleSessionStateChange(newState)
        }
        self.session.onStyleChange = { [weak self] _ in
            guard let self, self.session.state.isVisible else { return }
            self.showOrUpdatePreview(
                state: self.session.state,
                near: self.capturedSnapshot?.selectionBoundsAppKit
            )
        }
        self.proactiveController?.onStateChange = { [weak self] newState in
            self?.handleProactiveStateChange(newState)
        }
        self.voiceRecorder?.onStateChange = { [weak self] newState in
            self?.handleVoiceHUDStateChange(newState)
        }
        self.monitor.onSnapshotChanged = { [weak self] snapshot in
            self?.handleSelectionSnapshot(snapshot)
        }
        self.monitor.onKeystrokeActivity = { [weak self] isKeyDown, isDeletion, shouldArmPause in
            Task { @MainActor [weak self] in
                self?.handleKeystrokeActivity(
                    isKeyDown: isKeyDown,
                    isDeletion: isDeletion,
                    shouldArmPause: shouldArmPause
                )
            }
        }
        self.monitor.onDocumentValueChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleDocumentValueChanged()
            }
        }
    }

    func start() {
        monitor.start()
        if appSwitchObserver == nil {
            appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    return
                }
                Task { @MainActor [weak self] in
                    self?.handleFrontmostAppChanged(to: app.processIdentifier)
                }
            }
        }
    }

    func stop() {
        if let observer = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appSwitchObserver = nil
        }
        cancelPostDictationLearning()
        cancelProactiveTimers()
        proactiveController?.notifyContextChanged()
        hideProactiveChip()
        monitor.stop()
        dismissAll()
    }

    func dismissAll() {
        cancelPostDictationLearning()
        cancelProactiveTimers()
        proactiveController?.notifyContextChanged()
        hideProactiveChip()
        activeProactiveCandidate = nil
        cancelVoiceTurn()
        session.dismiss()
        hidePill()
        hidePreview()
        hideToast()
        capturedSnapshot = nil
        latestSnapshot = nil
    }

    func notifyProactivePreferenceChanged() {
        if !isProactiveEnabledProvider() {
            cancelProactiveTimers()
            proactiveController?.notifyContextChanged()
            hideProactiveChip()
            activeProactiveCandidate = nil
        }
    }

    /// Invoked by global shortcut (`Option + Shift + V`) or menu bar.
    /// - If already recording: finishes & applies (Word Diff preview for voice edit, caret insert for dictation).
    /// - If editable text is selected: launches Single-Pass Voice Editing (`source_text`).
    /// - Otherwise: launches real-time bilingual Live Voice Dictation at the current caret.
    func triggerVoiceFromHotkey() {
        guard let voiceRecorder else { return }

        if voiceRecorder.hudState.isConnectingOrListening {
            finishVoiceTurn()
            return
        }

        startVoiceCapture(isPushToTalk: false)
    }

    /// Invoked when the user holds Right Option (`Right ⌥`) past the arm delay.
    func triggerVoicePushToTalkStart() {
        guard let voiceRecorder else { return }
        if case .error = voiceRecorder.hudState {
            cancelVoiceTurn()
        }
        guard !voiceRecorder.hudState.isVisible else { return }
        startVoiceCapture(isPushToTalk: true)
    }

    /// Invoked when the user releases their held Push-to-Talk key.
    func triggerVoicePushToTalkFinish(tooShort: Bool) {
        guard let voiceRecorder, voiceTriggeredByHold else { return }

        switch voiceRecorder.hudState {
        case .awaitingExternalConsent, .error:
            // Keep first-time cloud consent and actionable errors (missing API key, mic denied)
            // on screen after the user releases Right Option so they can approve or open Settings.
            voiceTriggeredByHold = false
            return
        case .connecting:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                // macOS is showing the first-run Microphone alert; hand off to interactive HUD mode.
                voiceTriggeredByHold = false
                return
            }
            cancelVoiceTurn()
            return
        case .listening:
            if tooShort {
                cancelVoiceTurn()
                return
            }
            finishVoiceTurn()
        case .idle, .finalizing:
            voiceTriggeredByHold = false
        }
    }

    func cancelVoiceTurnFromPushToTalk() {
        guard voiceTriggeredByHold else { return }
        cancelVoiceTurn()
    }

    private func startVoiceCapture(isPushToTalk: Bool) {
        guard let voiceRecorder else { return }

        if IsSecureEventInputEnabled() {
            showToast("Voice dictation paused: Secure Keyboard Entry is active.")
            return
        }

        cancelPostDictationLearning()
        cancelProactiveTimers()
        proactiveController?.notifyContextChanged()
        hideProactiveChip()
        activeProactiveCandidate = nil
        session.dismiss()
        hidePreview()
        hidePill()
        hideToast()

        voiceTriggeredByHold = isPushToTalk
        activeVoiceHUDAnchorSession = nil
        let voiceProbe = monitor.probeVoiceAnchorAndContextSync()
        let vocabContext = VocabularyContext(
            appBundleID: voiceProbe.appBundleID,
            topicKeys: voiceProbe.topicKeys,
            liveTerms: voiceProbe.contextTerms
        )
        let probe = monitor.probeCurrentSelectionSync()
        if case .found(let snapshot) = probe {
            capturedVoiceSnapshot = snapshot
            capturedVoicePID = snapshot.pid
            capturedVoiceAnchorBounds = snapshot.selectionBoundsAppKit ?? voiceProbe.anchorBoundsAppKit
            capturedVoiceAnchorIsWindowFallback = (snapshot.selectionBoundsAppKit == nil) && voiceProbe.isWindowFallback
            capturedVoiceVocabularyContext = vocabContext
            voiceRecorder.requestConsentOrStart(
                sourceText: snapshot.selectedText,
                vocabularyContext: vocabContext
            )
        } else {
            capturedVoiceSnapshot = nil
            capturedVoicePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            capturedVoiceAnchorBounds = voiceProbe.anchorBoundsAppKit
            capturedVoiceAnchorIsWindowFallback = voiceProbe.isWindowFallback
            capturedVoiceVocabularyContext = vocabContext
            voiceRecorder.requestConsentOrStart(
                sourceText: nil,
                vocabularyContext: vocabContext
            )
        }
    }

    /// Invoked by global shortcut (`Option + Shift + R`) or menu bar "Refine Selection Now".
    /// If a Proactive suggestion is already pre-computed for the live sentence, promotes it in 0ms;
    /// otherwise strictly respects live probe results without falling back to stale snapshots.
    func triggerRefineFromHotkey() {
        guard !session.state.isLoading else { return }
        cancelVoiceTurn()

        if activateProactiveSuggestion() {
            return
        }

        cancelProactiveTimers()
        proactiveController?.notifyContextChanged()
        hideProactiveChip()
        activeProactiveCandidate = nil

        let probe = monitor.probeCurrentSelectionOrSentenceSync()
        switch probe {
        case .found(let snapshot):
            lastPillAnchorRect = nil
            latestSnapshot = snapshot
            triggerRefine(with: snapshot)
        default:
            latestSnapshot = nil
            hidePill()
            if let hint = probe.userHint {
                showToast(hint)
            }
        }
    }

    // MARK: - Selection, Keystroke & App Switch Handling

    private func handleFrontmostAppChanged(to pid: pid_t) {
        cancelPostDictationLearning()
        cancelProactiveTimers()
        proactiveController?.notifyContextChanged()
        hideProactiveChip()
        activeProactiveCandidate = nil

        if let capturedPID = capturedSnapshot?.pid, pid != capturedPID {
            // Stop intercepting keys immediately when switching to another app so we never hijack typing elsewhere.
            keyInterceptor?.stop()
            session.notifySelectionChanged(currentAnchor: nil)
        }
        if let latestPID = latestSnapshot?.pid, pid != latestPID {
            latestSnapshot = nil
            hidePill()
        }
    }

    private func handleSelectionSnapshot(_ snapshot: MacSelectionSnapshot?) {
        latestSnapshot = snapshot

        if snapshot != nil {
            // Passive selection takes precedence — hide any proactive chip so UIs never overlap.
            cancelProactiveTimers()
            proactiveController?.notifyContextChanged()
            hideProactiveChip()
            activeProactiveCandidate = nil
        }

        if session.state.isVisible {
            session.notifySelectionChanged(currentAnchor: snapshot?.toAnchor())
            return
        }

        guard let snapshot else {
            hidePill()
            return
        }

        showPill(near: snapshot.selectionBoundsAppKit)
    }

    private func handleKeystrokeActivity(isKeyDown: Bool, isDeletion: Bool, shouldArmPause: Bool) {
        keystrokeGeneration &+= 1
        if isDeletion {
            lastDeletionTimestamp = Date()
        }

        // Instant <50ms dismissal on keyDown so typing flow is never interrupted or visually obscured.
        cancelProactiveTimers()
        if proactiveController?.state.isVisible == true {
            proactiveController?.notifyUserTyped()
            hideProactiveChip()
            activeProactiveCandidate = nil
        } else if isKeyDown {
            proactiveController?.notifyUserTyped()
        }

        guard !isKeyDown,
              shouldArmPause,
              canArmProactiveTimers() else {
            return
        }

        scheduleProactivePauseChecks(generation: keystrokeGeneration)
    }

    private func handleDocumentValueChanged() {
        // Ignore value-change echoes caused by SmallDiff's own verified Cmd+V replacement.
        if let suppressUntil = suppressProactiveUntil, Date() < suppressUntil {
            return
        }

        keystrokeGeneration &+= 1
        cancelProactiveTimers()
        if proactiveController?.state.isVisible == true {
            proactiveController?.notifyUserTyped()
            hideProactiveChip()
            activeProactiveCandidate = nil
        }

        guard canArmProactiveTimers() else { return }
        scheduleProactivePauseChecks(generation: keystrokeGeneration)
    }

    private func canArmProactiveTimers() -> Bool {
        if let suppressUntil = suppressProactiveUntil, Date() < suppressUntil {
            return false
        }
        return proactiveController != nil
            && isProactiveEnabledProvider()
            && !session.state.isVisible
            && latestSnapshot == nil
    }

    private func scheduleProactivePauseChecks(generation: UInt64) {
        cancelProactiveTimers()

        // 1.0s Sentence-End probe (only triggers if sentence ends with `.`, `?`, `!`).
        let sentenceCheck = DispatchWorkItem { [weak self] in
            self?.runProactiveProbe(expectedGeneration: generation, elapsedIdleMs: ProactiveTimings.sentenceEndDelayMs)
        }
        sentenceEndTimer = sentenceCheck
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(ProactiveTimings.sentenceEndDelayMs),
            execute: sentenceCheck
        )

        // 2.2s Idle-Pause probe (handles unpunctuated chat sentences like Slack/Messages).
        let idleCheck = DispatchWorkItem { [weak self] in
            self?.runProactiveProbe(expectedGeneration: generation, elapsedIdleMs: ProactiveTimings.idlePauseDelayMs)
        }
        idlePauseTimer = idleCheck
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(ProactiveTimings.idlePauseDelayMs),
            execute: idleCheck
        )
    }

    private func runProactiveProbe(expectedGeneration: UInt64, elapsedIdleMs: Int) {
        guard expectedGeneration == keystrokeGeneration,
              let proactiveController,
              canArmProactiveTimers(),
              !proactiveController.state.isVisible else {
            return
        }

        // Respect post-deletion cooldown so covert self-revision bursts never trigger unwanted inference.
        if let lastDel = lastDeletionTimestamp {
            let msSinceDel = Int(Date().timeIntervalSince(lastDel) * 1000)
            if msSinceDel < ProactiveTimings.postDeletionCooldownMs {
                return
            }
        }

        monitor.probeProactiveSentenceReadOnlyAsync { [weak self] candidate in
            guard let self,
                  expectedGeneration == self.keystrokeGeneration,
                  let candidate,
                  !self.session.state.isVisible,
                  self.latestSnapshot == nil else {
                return
            }

            let launched = proactiveController.evaluateCandidate(
                anchor: candidate.toAnchor(),
                bundleIdentifier: candidate.bundleIdentifier,
                isSecureField: IsSecureEventInputEnabled(),
                isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                elapsedIdleMs: elapsedIdleMs
            )
            if launched {
                self.activeProactiveCandidate = candidate
                // Cancel the slower idle timer if sentence-end already triggered.
                self.idlePauseTimer?.cancel()
                self.idlePauseTimer = nil
            }
        }
    }

    private func cancelProactiveTimers() {
        sentenceEndTimer?.cancel()
        sentenceEndTimer = nil
        idlePauseTimer?.cancel()
        idlePauseTimer = nil
    }

    private func handleProactiveStateChange(_ state: ProactiveState) {
        guard case .ready(let suggestion) = state,
              let revised = suggestion.revisedText,
              !session.state.isVisible,
              latestSnapshot == nil else {
            hideProactiveChip()
            return
        }

        showProactiveChip(
            previewText: revised,
            near: activeProactiveCandidate?.sentenceBoundsAppKit
        )
    }

    @discardableResult
    private func activateProactiveSuggestion(showStaleToastOnFailure: Bool = false) -> Bool {
        guard let proactiveController,
              proactiveController.state.isVisible,
              let candidate = activeProactiveCandidate else {
            return false
        }

        let chipFrame = (proactiveChipPanel?.isVisible == true) ? proactiveChipPanel?.frame : nil
        guard let suggestion = proactiveController.consumeReadySuggestion() else {
            return false
        }
        hideProactiveChip()
        activeProactiveCandidate = nil
        cancelProactiveTimers()

        guard let liveSnapshot = monitor.selectProactiveCandidateSync(candidate) else {
            if showStaleToastOnFailure {
                showToast("Text changed — keep typing or press ⌥⇧R to refine.")
            }
            return false
        }

        lastPillAnchorRect = chipFrame
        activePopoverAnchorSession = nil
        capturedSnapshot = liveSnapshot
        latestSnapshot = liveSnapshot
        hidePill()
        hideToast()

        return session.presentPrecomputed(
            anchor: liveSnapshot.toAnchor(),
            outcome: suggestion.outcome,
            style: suggestion.style,
            isSecureField: IsSecureEventInputEnabled()
        )
    }

    private func dismissProactiveSuggestion() {
        cancelProactiveTimers()
        proactiveController?.dismissCurrentSuggestion()
        hideProactiveChip()
        activeProactiveCandidate = nil
    }

    private func showProactiveChip(previewText: String, near sentenceBounds: CGRect?) {
        let view = ProactiveChipView(
            previewText: previewText,
            onInspect: { [weak self] in
                _ = self?.activateProactiveSuggestion(showStaleToastOnFailure: true)
            },
            onDismiss: { [weak self] in
                self?.dismissProactiveSuggestion()
            }
        )

        if let hosting = proactiveChipHostingView, let panel = proactiveChipPanel {
            hosting.rootView = view
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            let origin = panelOrigin(near: sentenceBounds, size: size, preferAbove: true)
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            panel.orderFrontRegardless()
        } else {
            let hosting = FirstMouseHostingView(rootView: view)
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            let origin = panelOrigin(near: sentenceBounds, size: size, preferAbove: true)
            let panel = NonActivatingPanel(contentRect: NSRect(origin: origin, size: size))
            hosting.frame = NSRect(origin: .zero, size: size)
            panel.contentView = hosting
            panel.orderFrontRegardless()
            proactiveChipHostingView = hosting
            proactiveChipPanel = panel
        }
    }

    private func hideProactiveChip() {
        proactiveChipPanel?.orderOut(nil)
    }

    // MARK: - Actions

    private func triggerRefineFromPill() {
        let pillFrame = (pillPanel?.isVisible == true) ? pillPanel?.frame : nil
        let probe = monitor.probeCurrentSelectionSync()
        guard case .found(let snapshot) = probe else {
            latestSnapshot = nil
            hidePill()
            if let hint = probe.userHint {
                showToast(hint)
            }
            return
        }
        lastPillAnchorRect = pillFrame
        latestSnapshot = snapshot
        triggerRefine(with: snapshot)
    }

    private func triggerRefine(with snapshot: MacSelectionSnapshot) {
        activePopoverAnchorSession = nil
        capturedSnapshot = snapshot
        hidePill()
        hideToast()
        session.requestRefine(
            anchor: snapshot.toAnchor(),
            isSecureField: IsSecureEventInputEnabled(),
            hasFullAccess: true
        )
    }

    private func switchStyle(_ newStyle: RefineStyle) {
        let live = monitor.captureCurrentSnapshotSync()
        _ = session.switchStyle(newStyle, currentAnchor: live?.toAnchor())
    }

    private func toggleStyleFromKeyboard() {
        let next: RefineStyle = (session.activeStyle == .minimal) ? .native : .minimal
        switchStyle(next)
    }

    private func performReplace() {
        guard let expected = capturedSnapshot else {
            session.notifySelectionChanged(currentAnchor: nil)
            return
        }

        let live = monitor.captureCurrentSnapshotSync()
        let prep = session.prepareReplacement(currentAnchor: live?.toAnchor())
        guard case .success(let revisedText) = prep else {
            return
        }

        do {
            try replacer.replaceSelection(
                expected: expected,
                with: revisedText,
                captureLiveSnapshot: { live }
            )
            proactiveController?.rememberAcceptedRevision(
                sourceID: expected.toAnchor().sourceID,
                revisedText: revisedText,
                style: session.activeStyle
            )
            if let voiceConfigManager, voiceConfigManager.activeConfig.adaptiveVocabularyEnabled {
                let learned = PostDictationEditLearner.extractCorrectedTerms(
                    insertedText: expected.selectedText,
                    updatedFieldText: revisedText,
                    tokenize: AppleNaturalLanguageVocabulary.tokenizeWords
                )
                if !learned.isEmpty {
                    voiceConfigManager.recordAdaptiveTerms(
                        learned,
                        source: .userCorrection,
                        appBundleID: expected.bundleIdentifier
                    )
                }
            }
            suppressProactiveUntil = Date().addingTimeInterval(1.5)
            cancelProactiveTimers()
            latestSnapshot = nil
            capturedSnapshot = nil
            session.didCompleteReplacement()
            hidePreview()
            hidePill()
        } catch {
            session.notifySelectionChanged(currentAnchor: nil)
        }
    }

    private func handleEnterKey() {
        if let voiceRecorder, voiceRecorder.hudState.isVisible {
            switch voiceRecorder.hudState {
            case .awaitingExternalConsent:
                approveVoiceConsent()
            case .connecting, .listening:
                finishVoiceTurn()
            default:
                break
            }
            return
        }

        switch session.state {
        case .preview(_, let outcome, _, let isStale):
            guard !isStale else { return }
            if session.state.canReplace {
                performReplace()
            } else if case .looksGood = outcome {
                cancelSession()
            }
        case .awaitingExternalConsent:
            approveExternalConsent()
        default:
            break
        }
    }

    private func handleEscapeKey() {
        if let voiceRecorder, voiceRecorder.hudState.isVisible {
            cancelVoiceTurn()
            return
        }
        cancelSession()
    }

    private func approveExternalConsent() {
        let live = monitor.captureCurrentSnapshotSync()
        _ = session.approveExternalConsentAndProceed(currentAnchor: live?.toAnchor())
    }

    private func retryRefine() {
        let live = monitor.captureCurrentSnapshotSync()
        _ = session.retry(currentAnchor: live?.toAnchor())
    }

    private func cancelSession() {
        let previous = capturedSnapshot
        capturedSnapshot = nil
        if let previous, previous.wasAutoSelectedSentence {
            // Restore the user's pre-selection caret so pressing a key next resumes typing instead of overwriting the sentence.
            latestSnapshot = nil
            monitor.restoreCaretAfterAutoSelectCancelSync(previous)
        }
        session.cancel()
        hidePreview()
    }

    // MARK: - SayKey Live Voice & Single-Pass Voice Editing

    private func approveVoiceConsent() {
        voiceRecorder?.approveConsentAndStart()
    }

    private func retryVoiceTurn() {
        guard let voiceRecorder else { return }
        voiceTriggeredByHold = false
        voiceRecorder.startRecording(
            sourceText: capturedVoiceSnapshot?.selectedText,
            vocabularyContext: capturedVoiceVocabularyContext
        )
    }

    private func cancelVoiceTurn() {
        voiceRecorder?.cancel()
        capturedVoiceSnapshot = nil
        capturedVoicePID = nil
        capturedVoiceVocabularyContext = VocabularyContext()
        capturedVoiceAnchorBounds = nil
        capturedVoiceAnchorIsWindowFallback = false
        activeVoiceHUDAnchorSession = nil
        voiceTriggeredByHold = false
        hideVoiceHUD()
    }

    private func finishVoiceTurn() {
        guard let voiceRecorder else { return }
        let voiceSnapshot = capturedVoiceSnapshot
        let voicePID = capturedVoicePID
        let voiceVocabContext = capturedVoiceVocabularyContext
        let voiceAnchorBounds = voiceSnapshot?.selectionBoundsAppKit ?? capturedVoiceAnchorBounds ?? lastPillAnchorRect
        let toastAnchorBounds = capturedVoiceAnchorBounds
        let toastIsWindowFallback = capturedVoiceAnchorIsWindowFallback
        voiceTriggeredByHold = false

        Task { @MainActor [weak self] in
            let result = await voiceRecorder.stopAndFinalize()
            guard let self else { return }
            switch result {
            case .success(let transcription):
                self.capturedVoiceSnapshot = nil
                self.capturedVoicePID = nil
                self.capturedVoiceVocabularyContext = VocabularyContext()
                self.capturedVoiceAnchorBounds = nil
                self.capturedVoiceAnchorIsWindowFallback = false
                self.activeVoiceHUDAnchorSession = nil
                self.hideVoiceHUD()

                if let voiceSnapshot {
                    // Single-pass Voice Edit -> promote straight into SmallDiff's Word Diff Preview Popover!
                    let original = voiceSnapshot.selectedText
                    let revised = transcription.text
                    let outcome: RefineOutcome
                    if revised == original {
                        outcome = .looksGood
                    } else {
                        outcome = .refined(
                            original: original,
                            revised: revised,
                            segments: WordDiffEngine.diff(original: original, revised: revised)
                        )
                    }
                    self.lastPillAnchorRect = voiceAnchorBounds
                    self.activePopoverAnchorSession = nil
                    self.capturedSnapshot = voiceSnapshot
                    self.latestSnapshot = voiceSnapshot
                    _ = self.session.presentPrecomputed(
                        anchor: voiceSnapshot.toAnchor(),
                        outcome: outcome,
                        style: .minimal,
                        isSecureField: IsSecureEventInputEnabled()
                    )
                } else {
                    // Caret Live Dictation -> insert cleanly into active app with Cmd+Z undo
                    let spoken = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !spoken.isEmpty else { return }
                    if let voicePID {
                        do {
                            try self.replacer.insertDictatedText(spoken, expectedPID: voicePID)
                            self.suppressProactiveUntil = Date().addingTimeInterval(1.5)
                            self.schedulePostDictationLearning(
                                insertedText: spoken,
                                expectedPID: voicePID,
                                context: voiceVocabContext
                            )
                            self.showToast(
                                "Inserted via SayKey · ⌘Z to undo",
                                near: toastAnchorBounds,
                                isWindowFallback: toastIsWindowFallback,
                                preferVoiceAnchor: true
                            )
                        } catch {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(spoken, forType: .string)
                            self.showToast(
                                "Copied transcript — target app changed",
                                near: toastAnchorBounds,
                                isWindowFallback: toastIsWindowFallback,
                                preferVoiceAnchor: true
                            )
                        }
                    } else {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(spoken, forType: .string)
                        self.showToast(
                            "Copied SayKey transcript",
                            near: toastAnchorBounds,
                            isWindowFallback: toastIsWindowFallback,
                            preferVoiceAnchor: true
                        )
                    }
                }

            case .failure:
                // Error state is rendered cleanly inside VoiceHUDView (Retry / Voice Settings).
                break
            }
        }
    }

    /// Passively checks the focused non-secure field at 8s and 20s after SayKey insertion.
    /// If the user fixed a misheard proper noun or technical term, learns ONLY the sanitized
    /// short term locally with `.userCorrection` priority and cancels further checks.
    private func schedulePostDictationLearning(
        insertedText: String,
        expectedPID: pid_t,
        context: VocabularyContext
    ) {
        cancelPostDictationLearning()
        guard let voiceConfigManager,
              voiceConfigManager.activeConfig.adaptiveVocabularyEnabled else {
            return
        }

        let delays: [TimeInterval] = [8.0, 20.0]
        for delay in delays {
            let item = DispatchWorkItem { [weak self] in
                guard let self,
                      let voiceConfigManager = self.voiceConfigManager,
                      voiceConfigManager.activeConfig.adaptiveVocabularyEnabled,
                      let liveField = self.monitor.readFocusedEditableTextSync(expectedPID: expectedPID) else {
                    return
                }
                let learned = PostDictationEditLearner.extractCorrectedTerms(
                    insertedText: insertedText,
                    updatedFieldText: liveField,
                    tokenize: AppleNaturalLanguageVocabulary.tokenizeWords
                )
                if !learned.isEmpty {
                    voiceConfigManager.recordAdaptiveTerms(
                        learned,
                        source: .userCorrection,
                        appBundleID: context.appBundleID,
                        topicKeys: context.topicKeys
                    )
                    self.cancelPostDictationLearning()
                }
            }
            postDictationLearnWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func cancelPostDictationLearning() {
        for item in postDictationLearnWorkItems {
            item.cancel()
        }
        postDictationLearnWorkItems.removeAll(keepingCapacity: false)
    }

    private func handleVoiceHUDStateChange(_ state: MacVoiceHUDState) {
        if !state.isVisible {
            hideVoiceHUD()
            return
        }
        hidePill()
        hideProactiveChip()
        showOrUpdateVoiceHUD(state: state)
    }

    private func showOrUpdateVoiceHUD(state: MacVoiceHUDState) {
        let cfg = voiceConfigManager?.activeConfig ?? .macOSDefault
        let holdKeyLabel = voiceTriggeredByHold ? VoiceTriggerMode.holdRightOption.shortKeyLabel : nil
        let rootView = VoiceHUDView(
            state: state,
            engineBadge: cfg.engine.shortBadge,
            modeLabel: cfg.transcriptionMode.displayName,
            pushToTalkKeyLabel: holdKeyLabel,
            onFinish: { [weak self] in self?.finishVoiceTurn() },
            onCancel: { [weak self] in self?.cancelVoiceTurn() },
            onApproveConsent: { [weak self] in self?.approveVoiceConsent() },
            onRetry: { [weak self] in self?.retryVoiceTurn() },
            onOpenVoiceSettings: { [weak self] in
                self?.cancelVoiceTurn()
                self?.onOpenVoiceSettings()
            }
        )

        if let hosting = voiceHUDHostingView, let panel = voiceHUDPanel {
            hosting.rootView = rootView
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            let origin = pinnedVoiceHUDOrigin(for: size)
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            panel.orderFrontRegardless()
        } else {
            let hosting = FirstMouseHostingView(rootView: viewOrFallback(rootView))
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            let origin = pinnedVoiceHUDOrigin(for: size)
            let panel = NonActivatingPanel(contentRect: NSRect(origin: origin, size: size))
            hosting.frame = NSRect(origin: .zero, size: size)
            panel.contentView = hosting
            panel.orderFrontRegardless()
            voiceHUDHostingView = hosting
            voiceHUDPanel = panel
        }

        updateKeyInterceptorForVoiceHUD(state: state)
    }

    private func pinnedVoiceHUDOrigin(for size: CGSize) -> CGPoint {
        if let existing = activeVoiceHUDAnchorSession {
            return FloatingPanelGeometry.origin(for: size, in: existing)
        }

        let anchorBounds = capturedVoiceAnchorBounds
        let targetScreen: NSScreen?
        if let anchorBounds {
            let center = CGPoint(x: anchorBounds.midX, y: anchorBounds.midY)
            targetScreen = NSScreen.screens.first { $0.frame.contains(center) }
                ?? NSScreen.screens.first { $0.frame.intersects(anchorBounds) }
                ?? NSScreen.main
                ?? NSScreen.screens.first
        } else {
            targetScreen = NSScreen.main ?? NSScreen.screens.first
        }
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let session = FloatingPanelGeometry.makeVoiceHUDSession(
            inputBounds: anchorBounds,
            isWindowFallback: capturedVoiceAnchorIsWindowFallback,
            initialSize: size,
            visibleFrame: visible
        )
        activeVoiceHUDAnchorSession = session
        return FloatingPanelGeometry.origin(for: size, in: session)
    }

    private func viewOrFallback(_ view: VoiceHUDView) -> VoiceHUDView {
        view
    }

    private func updateKeyInterceptorForVoiceHUD(state: MacVoiceHUDState) {
        let allowKeys: Bool
        switch state {
        case .awaitingExternalConsent, .connecting, .listening:
            allowKeys = true
        case .finalizing, .error:
            allowKeys = false
        case .idle:
            keyInterceptor?.stop()
            return
        }

        let policy = PreviewKeyPolicy(
            allowEnter: allowKeys,
            allowEscape: true,
            allowToggleDiff: false,
            allowToggleStyle: false
        )
        if keyInterceptor == nil {
            keyInterceptor = PreviewKeyInterceptor(
                onEnter: { [weak self] in self?.handleEnterKey() },
                onEscape: { [weak self] in self?.handleEscapeKey() },
                onToggleDiff: { [weak self] in self?.session.toggleDiff() },
                onToggleStyle: { [weak self] in self?.toggleStyleFromKeyboard() }
            )
        }
        keyInterceptor?.updatePolicy(policy)
        keyInterceptor?.start()
    }

    private func hideVoiceHUD() {
        voiceHUDPanel?.orderOut(nil)
        activeVoiceHUDAnchorSession = nil
        if !session.state.isVisible {
            keyInterceptor?.stop()
        }
    }

    // MARK: - Panel Rendering & Positioning

    private func handleSessionStateChange(_ state: RefineSessionState) {
        if !state.isVisible {
            hidePreview()
            if let snapshot = latestSnapshot, voiceRecorder?.hudState.isVisible != true {
                showPill(near: snapshot.selectionBoundsAppKit)
            }
            return
        }

        hidePill()
        hideToast()
        showOrUpdatePreview(state: state, near: capturedSnapshot?.selectionBoundsAppKit)
    }

    private func showPill(near selectionBounds: CGRect?) {
        if pillPanel == nil {
            let view = RefinePillView { [weak self] in
                self?.triggerRefineFromPill()
            }
            let hosting = FirstMouseHostingView(rootView: view)
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            let origin = panelOrigin(near: selectionBounds, size: size, preferAbove: true)
            let panel = NonActivatingPanel(contentRect: NSRect(origin: origin, size: size))
            hosting.frame = NSRect(origin: .zero, size: size)
            panel.contentView = hosting
            pillHostingView = hosting
            pillPanel = panel
        }

        guard let hosting = pillHostingView, let panel = pillPanel else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let origin = panelOrigin(near: selectionBounds, size: size, preferAbove: true)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    private func hidePill() {
        pillPanel?.orderOut(nil)
    }

    private func showOrUpdatePreview(state: RefineSessionState, near selectionBounds: CGRect?) {
        let rootView = PreviewPopoverView(
            state: state,
            activeStyle: session.activeStyle,
            modelLabel: activeModelLabelProvider(),
            capturedCurrentSentence: capturedSnapshot?.wasAutoSelectedSentence ?? false,
            onSwitchStyle: { [weak self] style in self?.switchStyle(style) },
            onToggleDiff: { [weak self] in self?.session.toggleDiff() },
            onReplace: { [weak self] in self?.performReplace() },
            onCancel: { [weak self] in self?.cancelSession() },
            onRetry: { [weak self] in self?.retryRefine() },
            onApproveConsent: { [weak self] in self?.approveExternalConsent() }
        )

        if let hosting = previewHostingView, let panel = previewPanel {
            hosting.rootView = rootView
            hosting.layoutSubtreeIfNeeded()
            let fittingSize = hosting.fittingSize
            let origin = pinnedPopoverOrigin(near: selectionBounds ?? lastPillAnchorRect, size: fittingSize)
            panel.setFrame(NSRect(origin: origin, size: fittingSize), display: true)
            panel.orderFrontRegardless()
        } else {
            let hosting = FirstMouseHostingView(rootView: rootView)
            hosting.layoutSubtreeIfNeeded()
            let fittingSize = hosting.fittingSize
            let origin = pinnedPopoverOrigin(near: selectionBounds ?? lastPillAnchorRect, size: fittingSize)
            let panel = NonActivatingPanel(contentRect: NSRect(origin: origin, size: fittingSize))
            hosting.frame = NSRect(origin: .zero, size: fittingSize)
            panel.contentView = hosting
            panel.orderFrontRegardless()
            previewHostingView = hosting
            previewPanel = panel
        }

        updateKeyInterceptor(for: state)
    }

    private func pinnedPopoverOrigin(near selectionBounds: CGRect?, size: CGSize) -> CGPoint {
        if let existing = activePopoverAnchorSession {
            return FloatingPanelGeometry.origin(for: size, in: existing)
        }

        let fallbackMouse = NSEvent.mouseLocation
        let referencePoint = selectionBounds?.origin ?? fallbackMouse
        let targetScreen = NSScreen.screens.first { $0.frame.contains(referencePoint) } ?? NSScreen.main
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let session = FloatingPanelGeometry.makePopoverSession(
            selectionBounds: selectionBounds,
            fallbackMouseLocation: fallbackMouse,
            initialSize: size,
            visibleFrame: visible
        )
        activePopoverAnchorSession = session
        return FloatingPanelGeometry.origin(for: size, in: session)
    }

    private func updateKeyInterceptor(for state: RefineSessionState) {
        let isSameHostApp: Bool
        if let capturedPID = capturedSnapshot?.pid,
           let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            isSameHostApp = (capturedPID == frontmostPID)
        } else {
            isSameHostApp = false
        }

        guard isSameHostApp else {
            keyInterceptor?.stop()
            return
        }

        let policy: PreviewKeyPolicy
        switch state {
        case .idle:
            keyInterceptor?.stop()
            return
        case .awaitingExternalConsent:
            policy = PreviewKeyPolicy(allowEnter: true, allowEscape: true, allowToggleDiff: false, allowToggleStyle: true)
        case .loading:
            policy = PreviewKeyPolicy(allowEnter: false, allowEscape: true, allowToggleDiff: false, allowToggleStyle: false)
        case .preview(_, let outcome, _, let isStale):
            if isStale {
                // Never hijack typing once the user has moved on or edited the document; they can still click Copy/Cancel.
                keyInterceptor?.stop()
                return
            }
            policy = PreviewKeyPolicy(
                allowEnter: true,
                allowEscape: true,
                allowToggleDiff: outcome.hasChanges,
                allowToggleStyle: true
            )
        case .error(_, _, let isStale):
            if isStale {
                keyInterceptor?.stop()
                return
            }
            policy = PreviewKeyPolicy(allowEnter: false, allowEscape: true, allowToggleDiff: false, allowToggleStyle: false)
        }

        if keyInterceptor == nil {
            keyInterceptor = PreviewKeyInterceptor(
                onEnter: { [weak self] in self?.handleEnterKey() },
                onEscape: { [weak self] in self?.handleEscapeKey() },
                onToggleDiff: { [weak self] in self?.session.toggleDiff() },
                onToggleStyle: { [weak self] in self?.toggleStyleFromKeyboard() }
            )
        }
        keyInterceptor?.updatePolicy(policy)
        keyInterceptor?.start()
    }

    private func hidePreview() {
        keyInterceptor?.stop()
        previewPanel?.orderOut(nil)
        activePopoverAnchorSession = nil
        lastPillAnchorRect = nil
    }

    private func showToast(
        _ message: String,
        near anchorBounds: CGRect? = nil,
        isWindowFallback: Bool = false,
        preferVoiceAnchor: Bool = false
    ) {
        toastHideWorkItem?.cancel()
        let hosting = NSHostingView(rootView: StatusToastHUDView(message: message))
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize

        let origin: CGPoint
        if anchorBounds != nil || preferVoiceAnchor {
            let targetScreen: NSScreen?
            if let anchorBounds {
                let center = CGPoint(x: anchorBounds.midX, y: anchorBounds.midY)
                targetScreen = NSScreen.screens.first { $0.frame.contains(center) }
                    ?? NSScreen.screens.first { $0.frame.intersects(anchorBounds) }
                    ?? NSScreen.main
                    ?? NSScreen.screens.first
            } else {
                targetScreen = NSScreen.main ?? NSScreen.screens.first
            }
            let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let toastSession = FloatingPanelGeometry.makeVoiceHUDSession(
                inputBounds: anchorBounds,
                isWindowFallback: isWindowFallback,
                initialSize: size,
                visibleFrame: visible
            )
            origin = FloatingPanelGeometry.origin(for: size, in: toastSession)
        } else {
            origin = panelOrigin(near: nil, size: size, preferAbove: true)
        }

        if let panel = toastPanel {
            hosting.frame = NSRect(origin: .zero, size: size)
            panel.contentView = hosting
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            panel.orderFrontRegardless()
        } else {
            let panel = NonActivatingPanel(contentRect: NSRect(origin: origin, size: size))
            panel.ignoresMouseEvents = true
            hosting.frame = NSRect(origin: .zero, size: size)
            panel.contentView = hosting
            panel.orderFrontRegardless()
            toastPanel = panel
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.hideToast()
        }
        toastHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: workItem)
    }

    private func hideToast() {
        toastHideWorkItem?.cancel()
        toastHideWorkItem = nil
        toastPanel?.orderOut(nil)
    }

    private func panelOrigin(near selectionBounds: CGRect?, size: CGSize, preferAbove: Bool) -> CGPoint {
        let anchorRect: CGRect
        if let selectionBounds {
            anchorRect = selectionBounds
        } else {
            let mouse = NSEvent.mouseLocation
            anchorRect = CGRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        }

        let targetScreen = NSScreen.screens.first { $0.frame.contains(anchorRect.origin) } ?? NSScreen.main
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 6
        var x = anchorRect.minX
        var y: CGFloat
        if preferAbove {
            y = anchorRect.maxY + gap
            if y + size.height > visible.maxY {
                y = anchorRect.minY - size.height - gap
            }
        } else {
            y = anchorRect.minY - size.height - gap
            if y < visible.minY {
                y = anchorRect.maxY + gap
            }
        }

        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        y = min(max(y, visible.minY + 8), visible.maxY - size.height - 8)
        return CGPoint(x: x, y: y)
    }
}
