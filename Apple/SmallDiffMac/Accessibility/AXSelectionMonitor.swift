import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import SmallDiffCore

struct MacSelectionSnapshot {
    let pid: pid_t
    let bundleIdentifier: String?
    let element: AXUIElement
    let selectedRange: CFRange?
    let markerRangeHash: Int?
    let selectedText: String
    let valueDigest: String?
    let selectionBoundsAppKit: CGRect?
    let wasAutoSelectedSentence: Bool
    let originalCaretRange: CFRange?

    init(
        pid: pid_t,
        bundleIdentifier: String?,
        element: AXUIElement,
        selectedRange: CFRange?,
        markerRangeHash: Int?,
        selectedText: String,
        valueDigest: String?,
        selectionBoundsAppKit: CGRect?,
        wasAutoSelectedSentence: Bool = false,
        originalCaretRange: CFRange? = nil
    ) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.element = element
        self.selectedRange = selectedRange
        self.markerRangeHash = markerRangeHash
        self.selectedText = selectedText
        self.valueDigest = valueDigest
        self.selectionBoundsAppKit = selectionBoundsAppKit
        self.wasAutoSelectedSentence = wasAutoSelectedSentence
        self.originalCaretRange = originalCaretRange
    }

    func toAnchor() -> SelectionAnchor {
        let contextKey: String?
        if let valueDigest, let markerRangeHash {
            contextKey = "\(valueDigest)#m\(markerRangeHash)"
        } else if let valueDigest {
            contextKey = valueDigest
        } else if let markerRangeHash {
            contextKey = "m\(markerRangeHash)"
        } else {
            contextKey = nil
        }

        return SelectionAnchor(
            sourceID: "\(pid):\(CFHash(element))",
            selectedText: selectedText,
            rangeLocation: selectedRange?.location,
            rangeLength: selectedRange?.length,
            contextDigest: contextKey
        )
    }

    func matchesElementAndSelection(_ other: MacSelectionSnapshot) -> Bool {
        pid == other.pid
            && CFEqual(element, other.element)
            && selectedRange?.location == other.selectedRange?.location
            && selectedRange?.length == other.selectedRange?.length
            && markerRangeHash == other.markerRangeHash
            && selectedText == other.selectedText
            && valueDigest == other.valueDigest
    }
}

/// Read-only snapshot of a completed sentence around the caret for macOS Proactive mode.
/// Captured without mutating the editor's selection or caret so ongoing typing is never disrupted.
struct MacProactiveCandidate {
    let pid: pid_t
    let bundleIdentifier: String?
    let element: AXUIElement
    let sentenceRange: CFRange
    let caretRange: CFRange
    let sentenceText: String
    let valueDigest: String
    let sentenceBoundsAppKit: CGRect?

    func toAnchor() -> SelectionAnchor {
        SelectionAnchor(
            sourceID: "\(pid):\(CFHash(element))",
            selectedText: sentenceText,
            rangeLocation: sentenceRange.location,
            rangeLength: sentenceRange.length,
            contextDigest: valueDigest
        )
    }
}

enum SelectionProbeResult {
    case found(MacSelectionSnapshot)
    case untrusted
    case secureField
    case ownApp
    case noFocusedElement(appName: String?)
    case notEditable(role: String)
    case noSelection

    var snapshot: MacSelectionSnapshot? {
        if case .found(let s) = self { return s }
        return nil
    }

    var userHint: String? {
        switch self {
        case .found:
            return nil
        case .untrusted:
            return "Enable Accessibility permission in System Settings to refine text."
        case .secureField:
            return "Password fields are always blocked for privacy."
        case .ownApp:
            return "Use the Refine button in the Try It playground, or select text in another app."
        case .noFocusedElement(let appName):
            if let appName, !appName.isEmpty {
                return "\(appName) did not expose a focused text field to Accessibility."
            }
            return "Click inside an editable text field and select English text first."
        case .notEditable:
            return "Select text inside an editable input (e.g. TextEdit, Chrome textarea, Notes)."
        case .noSelection:
            return "Highlight the English words you want to refine first."
        }
    }
}

/// Observes focused editable text selections across macOS apps (TextEdit, Chrome textarea/contenteditable,
/// Safari, Notes, Mail, and Electron apps) using Accessibility API notifications, global mouse/key triggers,
/// and a lightweight active-app fallback poll.
final class AXSelectionMonitor {
    private static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "notion.id",
        "md.obsidian",
        "com.openai.chat"
    ]

    private static let editableRoles: Set<String> = [
        kAXTextAreaRole as String,
        kAXTextFieldRole as String,
        kAXComboBoxRole as String,
        "AXSearchField"
    ]

    private struct ProbeContext {
        let frontmostPID: pid_t?
        let frontmostBundleID: String?
        let frontmostAppName: String?
        let isSecureEventInput: Bool
        let primaryScreenHeight: CGFloat

        @MainActor
        static func captureCurrent() -> ProbeContext {
            let app = NSWorkspace.shared.frontmostApplication
            return ProbeContext(
                frontmostPID: app?.processIdentifier,
                frontmostBundleID: app?.bundleIdentifier,
                frontmostAppName: app?.localizedName,
                isSecureEventInput: IsSecureEventInputEnabled(),
                primaryScreenHeight: NSScreen.screens.first?.frame.height ?? 0
            )
        }
    }

    private static let nonTypingKeyCodes: Set<Int> = [
        kVK_Escape,
        kVK_Return,
        kVK_ANSI_KeypadEnter,
        kVK_Tab,
        kVK_LeftArrow,
        kVK_RightArrow,
        kVK_UpArrow,
        kVK_DownArrow,
        kVK_Home,
        kVK_End,
        kVK_PageUp,
        kVK_PageDown,
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
    ]

    var onSnapshotChanged: ((MacSelectionSnapshot?) -> Void)?
    /// Fired on keyDown/keyUp for Proactive pause timing & instant chip dismissal.
    /// Passes `(isKeyDown, isDeletionKey, shouldArmPause)` ONLY — never inspects or buffers typed characters.
    var onKeystrokeActivity: ((Bool, Bool, Bool) -> Void)?
    /// Fired when `kAXValueChangedNotification` arrives from an editable text control (Accessibility-only;
    /// covers IME, macOS Dictation, and environments where global keyUp events are unavailable).
    var onDocumentValueChanged: (() -> Void)?

    private let axQueue = DispatchQueue(label: "com.smalldiff.ax.monitor", qos: .userInteractive)
    private var workspaceObserver: NSObjectProtocol?
    private var mouseUpMonitor: Any?
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?
    private var fallbackPollTimer: Timer?
    private var pendingRefreshWorkItem: DispatchWorkItem?
    private var currentObserver: AXObserver?
    private var currentObservedPID: pid_t = 0
    private var enabledAXPIDs: Set<pid_t> = []
    private var lastDeliveredKey: String?
    private var isStarted = false
    private var appNapActivity: NSObjectProtocol?
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    deinit {
        stop()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        // Prevent macOS App Nap from throttling our menu-bar app's AX/event monitors.
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Monitoring editable text selections for SmallDiff"
        )

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self?.handleActivatedApp(app)
        }

        // Catch drag-selections, double-clicks, and Shift+Arrow selections in native and web inputs.
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.scheduleRefresh(delayMilliseconds: 65)
        }
        keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            let code = Int(event.keyCode)
            let isDelete = (code == kVK_Delete || code == kVK_ForwardDelete)
            // Dismiss any floating proactive chip immediately on ANY keyDown (including Esc, Arrows, Return, Cmd+...).
            self?.onKeystrokeActivity?(true, isDelete, false)
        }
        keyUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyUp]) { [weak self] event in
            self?.scheduleRefresh(delayMilliseconds: 85)
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if !mods.isEmpty { return }
            let code = Int(event.keyCode)
            if Self.nonTypingKeyCodes.contains(code) { return }
            let isDelete = (code == kVK_Delete || code == kVK_ForwardDelete)
            self?.onKeystrokeActivity?(false, isDelete, true)
        }

        // Lightweight fallback poll catches web/Electron editors that don't emit AXSelectedTextChanged reliably.
        fallbackPollTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            self?.scheduleRefresh(delayMilliseconds: 0)
        }

        if let frontmost = NSWorkspace.shared.frontmostApplication {
            handleActivatedApp(frontmost)
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false

        pendingRefreshWorkItem?.cancel()
        pendingRefreshWorkItem = nil

        if let appNapActivity {
            ProcessInfo.processInfo.endActivity(appNapActivity)
            self.appNapActivity = nil
        }

        fallbackPollTimer?.invalidate()
        fallbackPollTimer = nil

        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
            self.mouseUpMonitor = nil
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
            self.keyUpMonitor = nil
        }
        detachObserver()
        lastDeliveredKey = nil
    }

    func refreshNow() {
        scheduleRefresh(delayMilliseconds: 0)
    }

    /// Synchronous snapshot capture used for atomic pre-flight verification immediately before replacement.
    @MainActor
    func captureCurrentSnapshotSync() -> MacSelectionSnapshot? {
        probeCurrentSelectionSync().snapshot
    }

    /// Synchronous diagnostic probe used by manual shortcut (`Option + Shift + R`) to show clear feedback if blocked.
    @MainActor
    func probeCurrentSelectionSync() -> SelectionProbeResult {
        let context = ProbeContext.captureCurrent()
        return axQueue.sync {
            probeFocusedSelection(selfPID: selfPID, context: context)
        }
    }

    /// Used by `Option + Shift + R`: uses existing highlighted text first; if nothing is highlighted
    /// inside an editable field whose `kAXSelectedTextRangeAttribute` is settable, safely selects ONLY
    /// the current sentence around the cursor via `SentenceExtractor` and returns a verified snapshot.
    @MainActor
    func probeCurrentSelectionOrSentenceSync() -> SelectionProbeResult {
        let context = ProbeContext.captureCurrent()
        return axQueue.sync {
            let initial = probeFocusedSelection(selfPID: selfPID, context: context)
            guard case .noSelection = initial else {
                return initial
            }
            return trySelectCurrentSentenceAroundCaret(selfPID: selfPID, context: context) ?? .noSelection
        }
    }

    private func trySelectCurrentSentenceAroundCaret(
        selfPID: pid_t,
        context: ProbeContext
    ) -> SelectionProbeResult? {
        guard AccessibilityPermissions.isTrusted(prompt: false),
              !context.isSecureEventInput,
              let pid = context.frontmostPID,
              pid != selfPID else {
            return nil
        }

        guard let element = copyFocusedElement(for: pid) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.4)
        guard !isSecureTextElement(element) else { return .secureField }

        let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        guard isEditableElement(element, role: role) else { return nil }

        // Require settable AXSelectedTextRange so the user physically sees the exact sentence highlighted
        // and pre-flight replacement remains 100% atomic and range-verified.
        guard Self.isAttributeSettable(element, attribute: kAXSelectedTextRangeAttribute as CFString),
              let caretRange = Self.copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString),
              caretRange.length == 0,
              let fullText = Self.copyStringAttribute(element, attribute: kAXValueAttribute as CFString),
              let extracted = SentenceExtractor.extractSentence(in: fullText, caretUTF16Offset: caretRange.location) else {
            return nil
        }

        var targetRange = CFRange(location: extracted.locationUTF16, length: extracted.lengthUTF16)
        guard let axRange = AXValueCreate(.cfRange, &targetRange),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange) == .success else {
            return nil
        }

        // Re-probe so bounds, digest, and selected text come directly from the live element.
        guard case .found(let liveSnapshot) = probeFocusedSelection(selfPID: selfPID, context: context),
              liveSnapshot.selectedText == extracted.text else {
            // Restore original caret so we never leave the user's editor with an unintended selection.
            var restoreRange = caretRange
            if let axRestore = AXValueCreate(.cfRange, &restoreRange) {
                AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRestore)
            }
            return nil
        }

        return .found(
            MacSelectionSnapshot(
                pid: liveSnapshot.pid,
                bundleIdentifier: liveSnapshot.bundleIdentifier,
                element: liveSnapshot.element,
                selectedRange: liveSnapshot.selectedRange,
                markerRangeHash: liveSnapshot.markerRangeHash,
                selectedText: liveSnapshot.selectedText,
                valueDigest: liveSnapshot.valueDigest,
                selectionBoundsAppKit: liveSnapshot.selectionBoundsAppKit,
                wasAutoSelectedSentence: true,
                originalCaretRange: caretRange
            )
        )
    }

    /// Read-only background probe used by macOS Proactive mode after a typing pause.
    /// NEVER mutates the editor's caret or selection; fails closed if the field is secure, non-editable,
    /// already has an active selection, or does not expose settable `kAXSelectedTextRangeAttribute`.
    @MainActor
    func probeProactiveSentenceReadOnlyAsync(completion: @escaping @MainActor (MacProactiveCandidate?) -> Void) {
        let context = ProbeContext.captureCurrent()
        let selfPID = self.selfPID
        axQueue.async { [weak self] in
            let candidate = self?.probeProactiveSentenceReadOnly(selfPID: selfPID, context: context)
            DispatchQueue.main.async {
                completion(candidate)
            }
        }
    }

    private func probeProactiveSentenceReadOnly(
        selfPID: pid_t,
        context: ProbeContext
    ) -> MacProactiveCandidate? {
        guard AccessibilityPermissions.isTrusted(prompt: false),
              !context.isSecureEventInput,
              let pid = context.frontmostPID,
              pid != selfPID else {
            return nil
        }

        guard let element = copyFocusedElement(for: pid) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.4)
        guard !isSecureTextElement(element) else { return nil }

        let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        guard isEditableElement(element, role: role) else { return nil }

        guard Self.isAttributeSettable(element, attribute: kAXSelectedTextRangeAttribute as CFString),
              let caretRange = Self.copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString),
              caretRange.length == 0,
              let fullText = Self.copyStringAttribute(element, attribute: kAXValueAttribute as CFString),
              let extracted = SentenceExtractor.extractSentence(in: fullText, caretUTF16Offset: caretRange.location) else {
            return nil
        }

        let sentenceRange = CFRange(location: extracted.locationUTF16, length: extracted.lengthUTF16)
        let nsText = fullText as NSString
        guard sentenceRange.location >= 0,
              sentenceRange.length > 0,
              sentenceRange.location + sentenceRange.length <= nsText.length,
              nsText.substring(with: NSRange(location: sentenceRange.location, length: sentenceRange.length)) == extracted.text else {
            return nil
        }

        guard let digest = SelectionAnchor.localDigest(fullText) else {
            return nil
        }

        let exactQuartz = Self.copyBoundsForRange(element, range: sentenceRange)
            ?? Self.copyBoundsForRange(element, range: caretRange)
        let boundsAppKit: CGRect?
        if let exactQuartz {
            boundsAppKit = Self.convertQuartzRectToAppKit(exactQuartz, primaryScreenHeight: context.primaryScreenHeight)
        } else if let frame = Self.copyElementFrame(element) {
            if frame.height <= 64 {
                boundsAppKit = Self.convertQuartzRectToAppKit(frame, primaryScreenHeight: context.primaryScreenHeight)
            } else {
                // Multi-line web/Electron editors without AXBoundsForRange: anchor peripherally near the top-right edge of the input.
                let peripheralQuartz = CGRect(
                    x: max(frame.minX + 12, frame.maxX - 280),
                    y: frame.minY + 12,
                    width: min(260, max(40, frame.width - 24)),
                    height: 24
                )
                boundsAppKit = Self.convertQuartzRectToAppKit(peripheralQuartz, primaryScreenHeight: context.primaryScreenHeight)
            }
        } else {
            boundsAppKit = nil
        }

        return MacProactiveCandidate(
            pid: pid,
            bundleIdentifier: context.frontmostBundleID,
            element: element,
            sentenceRange: sentenceRange,
            caretRange: caretRange,
            sentenceText: extracted.text,
            valueDigest: digest,
            sentenceBoundsAppKit: boundsAppKit
        )
    }

    /// Invoked ONLY when the user explicitly clicks the Proactive Chip or presses `⌥⇧R` while a Proactive
    /// suggestion is ready. Verifies the live document and caret still match the pre-computed candidate,
    /// then highlights the exact sentence range so the user sees it selected and replacement stays 100% atomic.
    @MainActor
    func selectProactiveCandidateSync(_ candidate: MacProactiveCandidate) -> MacSelectionSnapshot? {
        let context = ProbeContext.captureCurrent()
        let selfPID = self.selfPID
        return axQueue.sync {
            guard AccessibilityPermissions.isTrusted(prompt: false),
                  !context.isSecureEventInput,
                  context.frontmostPID == candidate.pid,
                  let liveElement = copyFocusedElement(for: candidate.pid),
                  CFEqual(liveElement, candidate.element),
                  !isSecureTextElement(liveElement),
                  let liveCaret = Self.copyRangeAttribute(liveElement, attribute: kAXSelectedTextRangeAttribute as CFString),
                  liveCaret.location == candidate.caretRange.location,
                  liveCaret.length == 0,
                  let liveValue = Self.copyStringAttribute(liveElement, attribute: kAXValueAttribute as CFString),
                  SelectionAnchor.localDigest(liveValue) == candidate.valueDigest else {
                return nil
            }

            var targetRange = candidate.sentenceRange
            guard let axRange = AXValueCreate(.cfRange, &targetRange),
                  AXUIElementSetAttributeValue(liveElement, kAXSelectedTextRangeAttribute as CFString, axRange) == .success else {
                return nil
            }

            guard case .found(let liveSnapshot) = probeFocusedSelection(selfPID: selfPID, context: context),
                  liveSnapshot.selectedText == candidate.sentenceText else {
                var restore = liveCaret
                if let axRestore = AXValueCreate(.cfRange, &restore) {
                    AXUIElementSetAttributeValue(liveElement, kAXSelectedTextRangeAttribute as CFString, axRestore)
                }
                return nil
            }

            return MacSelectionSnapshot(
                pid: liveSnapshot.pid,
                bundleIdentifier: liveSnapshot.bundleIdentifier,
                element: liveSnapshot.element,
                selectedRange: liveSnapshot.selectedRange,
                markerRangeHash: liveSnapshot.markerRangeHash,
                selectedText: liveSnapshot.selectedText,
                valueDigest: liveSnapshot.valueDigest,
                selectionBoundsAppKit: liveSnapshot.selectionBoundsAppKit,
                wasAutoSelectedSentence: true,
                originalCaretRange: liveCaret
            )
        }
    }

    /// Safely restores the user's pre-selection caret when they cancel (Esc / Cancel) a popover that
    /// auto-selected the current sentence (via Proactive chip or `⌥⇧R`), preventing the next keystroke
    /// from accidentally overwriting the highlighted sentence. Verifies document & selection still match.
    @MainActor
    func restoreCaretAfterAutoSelectCancelSync(_ snapshot: MacSelectionSnapshot) {
        guard snapshot.wasAutoSelectedSentence,
              var restoreRange = snapshot.originalCaretRange else {
            return
        }
        let context = ProbeContext.captureCurrent()
        axQueue.sync {
            guard AccessibilityPermissions.isTrusted(prompt: false),
                  !context.isSecureEventInput,
                  context.frontmostPID == snapshot.pid,
                  let liveElement = copyFocusedElement(for: snapshot.pid),
                  CFEqual(liveElement, snapshot.element),
                  !isSecureTextElement(liveElement),
                  let liveRange = Self.copyRangeAttribute(liveElement, attribute: kAXSelectedTextRangeAttribute as CFString),
                  liveRange.location == snapshot.selectedRange?.location,
                  liveRange.length == snapshot.selectedRange?.length,
                  let liveValue = Self.copyStringAttribute(liveElement, attribute: kAXValueAttribute as CFString),
                  SelectionAnchor.localDigest(liveValue) == snapshot.valueDigest else {
                return
            }
            if let axRestore = AXValueCreate(.cfRange, &restoreRange) {
                AXUIElementSetAttributeValue(liveElement, kAXSelectedTextRangeAttribute as CFString, axRestore)
            }
        }
    }

    private func handleActivatedApp(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        if pid == selfPID {
            return
        }
        let bundleID = app.bundleIdentifier
        detachObserver()

        guard AccessibilityPermissions.isTrusted(prompt: false) else {
            DispatchQueue.main.async { [weak self] in
                self?.deliverSnapshot(nil)
            }
            return
        }

        if let bundleID, Self.chromiumBundleIDs.contains(bundleID) {
            axQueue.async { [weak self] in
                self?.enableWebAccessibilityOnce(pid: pid)
            }
        }

        attachObserver(to: pid)
        scheduleRefresh(delayMilliseconds: 90)
    }

    private func attachObserver(to pid: pid_t) {
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<AXSelectionMonitor>.fromOpaque(refcon).takeUnretainedValue()
            monitor.scheduleRefresh(delayMilliseconds: 45)
            if (notification as String) == (kAXValueChangedNotification as String) {
                monitor.handleValueChangedNotification(element: element)
            }
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.4)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let notifications: [CFString] = [
            kAXFocusedUIElementChangedNotification as CFString,
            kAXSelectedTextChangedNotification as CFString,
            kAXValueChangedNotification as CFString
        ]
        for name in notifications {
            AXObserverAddNotification(observer, appElement, name, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        currentObserver = observer
        currentObservedPID = pid
    }

    private func handleValueChangedNotification(element: AXUIElement) {
        axQueue.async { [weak self] in
            guard let self, self.isStarted else { return }
            let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
            // Ignore scrollbars, sliders, progress indicators, and non-editable chrome.
            guard !Self.isNonTextRole(role),
                  !self.isSecureTextElement(element),
                  self.isEditableElement(element, role: role) else {
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.onDocumentValueChanged?()
            }
        }
    }

    private static func isNonTextRole(_ role: String) -> Bool {
        role == (kAXScrollBarRole as String)
            || role == (kAXSliderRole as String)
            || role == (kAXProgressIndicatorRole as String)
            || role == (kAXValueIndicatorRole as String)
            || role == (kAXStaticTextRole as String)
    }

    private func detachObserver() {
        guard let observer = currentObserver else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        currentObserver = nil
        currentObservedPID = 0
    }

    /// Coalesces rapid mouse/key/observer triggers on the Main Thread, captures AppKit/Carbon state safely on Main,
    /// then dispatches the Accessibility IPC probe onto `axQueue`.
    private func scheduleRefresh(delayMilliseconds: Int) {
        let enqueueOnMain = { [weak self] in
            guard let self, self.isStarted else { return }
            self.pendingRefreshWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, self.isStarted else { return }
                let context = MainActor.assumeIsolated { ProbeContext.captureCurrent() }
                self.axQueue.async { [weak self] in
                    guard let self else { return }
                    let snapshot = self.probeFocusedSelection(selfPID: self.selfPID, context: context).snapshot
                    DispatchQueue.main.async { [weak self] in
                        self?.deliverSnapshot(snapshot)
                    }
                }
            }
            self.pendingRefreshWorkItem = workItem
            if delayMilliseconds <= 0 {
                DispatchQueue.main.async(execute: workItem)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMilliseconds), execute: workItem)
            }
        }

        if Thread.isMainThread {
            enqueueOnMain()
        } else {
            DispatchQueue.main.async(execute: enqueueOnMain)
        }
    }

    private func deliverSnapshot(_ snapshot: MacSelectionSnapshot?) {
        let key: String?
        if let snapshot {
            let anchor = snapshot.toAnchor()
            key = "\(anchor.sourceID)|\(anchor.rangeLocation ?? -1)|\(anchor.rangeLength ?? -1)|\(anchor.contextDigest ?? "")|\(anchor.selectedText)"
        } else {
            key = nil
        }

        guard key != lastDeliveredKey else { return }
        lastDeliveredKey = key
        onSnapshotChanged?(snapshot)
    }

    // MARK: - Low-level AX Inspection

    private func enableWebAccessibilityOnce(pid: pid_t) {
        guard !enabledAXPIDs.contains(pid) else { return }
        enabledAXPIDs.insert(pid)
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.4)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private func probeFocusedSelection(selfPID: pid_t, context: ProbeContext) -> SelectionProbeResult {
        guard AccessibilityPermissions.isTrusted(prompt: false) else {
            return .untrusted
        }

        // Hard guard: never read or act while Secure Event Input is active (passwords, Keychain prompts).
        if context.isSecureEventInput {
            return .secureField
        }

        guard let pid = context.frontmostPID else {
            return .noFocusedElement(appName: nil)
        }
        if pid == selfPID {
            return .ownApp
        }

        guard let element = copyFocusedElement(for: pid) else {
            // Enable web/Electron accessibility lazily in case the app isn't in our preset list.
            enableWebAccessibilityOnce(pid: pid)
            return .noFocusedElement(appName: context.frontmostAppName)
        }
        AXUIElementSetMessagingTimeout(element, 0.4)

        // Password field check via AXSubrole (element or immediate ancestors).
        if isSecureTextElement(element) {
            return .secureField
        }

        let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        if role == "AXWebArea" {
            enableWebAccessibilityOnce(pid: pid)
        }

        // Ensure target element is an editable text input (strictly reject read-only webpages/static text).
        guard isEditableElement(element, role: role) else {
            return .notEditable(role: role)
        }

        // Read selection range if available. If the app reports a 0-length range, stop immediately
        // (never process full text when nothing is selected).
        let selectedRange = Self.copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString)
        if let selectedRange, selectedRange.length <= 0 {
            return .noSelection
        }

        // Read selected text from kAXSelectedTextAttribute, or fall back to AXSelectedTextMarkerRange
        // for Chrome contenteditable, Safari, Mail, Notes, and Electron webviews.
        let markerRange = Self.copyAnyAttribute(element, attribute: "AXSelectedTextMarkerRange" as CFString)
        let markerRangeHash = markerRange.map { Int(CFHash($0)) }

        let rawSelectedText = Self.copyStringAttribute(element, attribute: kAXSelectedTextAttribute as CFString)
            ?? markerRange.flatMap { Self.copyStringForTextMarkerRange(element, markerRange: $0) }

        guard let selectedText = rawSelectedText,
              !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .noSelection
        }

        // Compute a local-only SHA-256 digest of the field value for staleness verification (never transmitted).
        let valueDigest = SelectionAnchor.localDigest(
            Self.copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
        )

        // Prefer exact selection bounds (range or marker range). Avoid huge whole-editor element frames so
        // FloatingPanelController falls back to mouse location right beside the highlighted text.
        let exactBoundsQuartz = selectedRange.flatMap { Self.copyBoundsForRange(element, range: $0) }
            ?? markerRange.flatMap { Self.copyBoundsForTextMarkerRange(element, markerRange: $0) }

        let boundsAppKit: CGRect?
        if let exactBoundsQuartz {
            boundsAppKit = Self.convertQuartzRectToAppKit(exactBoundsQuartz, primaryScreenHeight: context.primaryScreenHeight)
        } else if let frame = Self.copyElementFrame(element), frame.height <= 64 {
            // Single-line text fields have a tight, accurate frame; multi-line editors fall back to pointer location.
            boundsAppKit = Self.convertQuartzRectToAppKit(frame, primaryScreenHeight: context.primaryScreenHeight)
        } else {
            boundsAppKit = nil
        }

        return .found(
            MacSelectionSnapshot(
                pid: pid,
                bundleIdentifier: context.frontmostBundleID,
                element: element,
                selectedRange: selectedRange,
                markerRangeHash: markerRangeHash,
                selectedText: selectedText,
                valueDigest: valueDigest,
                selectionBoundsAppKit: boundsAppKit
            )
        )
    }

    private func copyFocusedElement(for pid: pid_t) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.4)

        var focusedRef: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        if focusStatus == .success,
           let focusedRef,
           CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            return unsafeBitCast(focusedRef, to: AXUIElement.self)
        }

        // Fallback to system-wide focused UI element (verifying it belongs to the frontmost app).
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.4)
        var sysRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &sysRef) == .success,
              let sysRef,
              CFGetTypeID(sysRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let sysElement = unsafeBitCast(sysRef, to: AXUIElement.self)
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(sysElement, &elementPID) == .success, elementPID == pid else {
            return nil
        }
        return sysElement
    }

    private func isSecureTextElement(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<4 {
            guard let node = current else { break }
            if let subrole = Self.copyStringAttribute(node, attribute: kAXSubroleAttribute as CFString),
               subrole == (kAXSecureTextFieldSubrole as String) {
                return true
            }
            current = Self.copyElementAttribute(node, attribute: kAXParentAttribute as CFString)
        }
        return false
    }

    private func isEditableElement(_ element: AXUIElement, role: String) -> Bool {
        let canSetSelectedText = Self.isAttributeSettable(element, attribute: kAXSelectedTextAttribute as CFString)
        let canSetValue = Self.isAttributeSettable(element, attribute: kAXValueAttribute as CFString)
        let isMarkedEditable = Self.copyBoolAttribute(element, attribute: "AXEditable" as CFString) == true
        let isEditableRole = Self.editableRoles.contains(role)

        if (isEditableRole && (canSetSelectedText || canSetValue)) || canSetSelectedText || isMarkedEditable {
            return true
        }

        // WebKit / Chromium rich text editors (contenteditable) expose AXEditableAncestor
        // or place focus on a child node inside an editable AXTextArea / AXGroup.
        if Self.copyElementAttribute(element, attribute: "AXEditableAncestor" as CFString) != nil {
            return true
        }

        var parent = Self.copyElementAttribute(element, attribute: kAXParentAttribute as CFString)
        for _ in 0..<3 {
            guard let node = parent else { break }
            let parentRole = Self.copyStringAttribute(node, attribute: kAXRoleAttribute as CFString) ?? ""
            if Self.copyBoolAttribute(node, attribute: "AXEditable" as CFString) == true
                || (Self.editableRoles.contains(parentRole)
                    && (Self.isAttributeSettable(node, attribute: kAXValueAttribute as CFString)
                        || Self.isAttributeSettable(node, attribute: kAXSelectedTextAttribute as CFString))) {
                return true
            }
            parent = Self.copyElementAttribute(node, attribute: kAXParentAttribute as CFString)
        }

        return false
    }

    private static func copyAnyAttribute(_ element: AXUIElement, attribute: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value
    }

    private static func copyElementAttribute(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        guard let value = copyAnyAttribute(element, attribute: attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        copyAnyAttribute(element, attribute: attribute) as? String
    }

    private static func copyBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        copyAnyAttribute(element, attribute: attribute) as? Bool
    }

    private static func isAttributeSettable(_ element: AXUIElement, attribute: CFString) -> Bool {
        var settable: DarwinBoolean = false
        let status = AXUIElementIsAttributeSettable(element, attribute, &settable)
        return status == .success && settable.boolValue
    }

    private static func copyRangeAttribute(_ element: AXUIElement, attribute: CFString) -> CFRange? {
        guard let value = copyAnyAttribute(element, attribute: attribute),
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeBitCast(value, to: AXValue.self)
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axValue, .cfRange, &range) else {
            return nil
        }
        return range
    }

    private static func copyStringForTextMarkerRange(_ element: AXUIElement, markerRange: CFTypeRef) -> String? {
        var out: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXStringForTextMarkerRange" as CFString,
            markerRange,
            &out
        )
        guard status == .success else { return nil }
        return out as? String
    }

    private static func copyBoundsForRange(_ element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        guard let rangeValue = AXValueCreate(.cfRange, &mutableRange) else {
            return nil
        }
        var out: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &out
        )
        guard status == .success,
              let out,
              CFGetTypeID(out) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeBitCast(out, to: AXValue.self)
        var rect = CGRect.zero
        guard AXValueGetValue(axValue, .cgRect, &rect), !rect.isNull, rect.width > 0 || rect.height > 0 else {
            return nil
        }
        return rect
    }

    private static func copyBoundsForTextMarkerRange(_ element: AXUIElement, markerRange: CFTypeRef) -> CGRect? {
        var out: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXBoundsForTextMarkerRange" as CFString,
            markerRange,
            &out
        )
        guard status == .success,
              let out,
              CFGetTypeID(out) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeBitCast(out, to: AXValue.self)
        var rect = CGRect.zero
        guard AXValueGetValue(axValue, .cgRect, &rect), !rect.isNull, rect.width > 0 || rect.height > 0 else {
            return nil
        }
        return rect
    }

    private static func copyElementFrame(_ element: AXUIElement) -> CGRect? {
        guard let posRef = copyAnyAttribute(element, attribute: kAXPositionAttribute as CFString),
              let sizeRef = copyAnyAttribute(element, attribute: kAXSizeAttribute as CFString),
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeBitCast(posRef, to: AXValue.self), .cgPoint, &origin)
        AXValueGetValue(unsafeBitCast(sizeRef, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    /// Converts top-left Quartz global display coordinates to bottom-left AppKit screen coordinates.
    static func convertQuartzRectToAppKit(_ quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        return CGRect(
            x: quartzRect.origin.x,
            y: primaryScreenHeight - quartzRect.origin.y - quartzRect.height,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }
}
