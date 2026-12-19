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
        // Use a stable source identity: when `valueDigest` is available, `pid + bundleID` avoids
        // false "Selection changed" banners caused by Chromium/Electron regenerating transient
        // AXUIElement / AXTextMarkerRange handles on every AX poll while `valueDigest + selectedRange + selectedText`
        // strictly verifies the exact input content and selection.
        let stableSourceID: String
        if valueDigest != nil, let bundleIdentifier, !bundleIdentifier.isEmpty {
            stableSourceID = "\(pid):\(bundleIdentifier)"
        } else {
            stableSourceID = "\(pid):\(CFHash(element))"
        }

        return SelectionAnchor(
            sourceID: stableSourceID,
            selectedText: selectedText,
            rangeLocation: selectedRange?.location,
            rangeLength: selectedRange?.length,
            contextDigest: valueDigest
        )
    }

    func matchesElementAndSelection(_ other: MacSelectionSnapshot) -> Bool {
        guard pid == other.pid,
              selectedRange?.location == other.selectedRange?.location,
              selectedRange?.length == other.selectedRange?.length,
              selectedText == other.selectedText,
              valueDigest == other.valueDigest else {
            return false
        }
        if CFEqual(element, other.element) {
            return true
        }
        // In Chromium/Electron contenteditable editors (AGY, Slack, Notion, Chrome),
        // polling may return a fresh AX child wrapper for the exact same input & selection.
        return valueDigest != nil && bundleIdentifier == other.bundleIdentifier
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

    struct MacVoiceAnchorProbe {
        let appBundleID: String?
        let topicKeys: [String]
        let contextTerms: [String]
        let anchorBoundsAppKit: CGRect?
        let isWindowFallback: Bool
    }

    /// Reads both privacy-safe local vocabulary context (harvested strictly in RAM with a 35 ms budget
    /// from active window title, open document siblings, focused input ±400 chars, bounded visible AX
    /// text nodes, and non-concealed short clipboard text — then immediately distilled via Apple's
    /// on-device `NLTagger(.nameType)` + `ContextTermExtractor` so raw screen prose is discarded at once)
    /// AND the AppKit screen bounds of the focused input box / caret (falling back to the focused window).
    @MainActor
    func probeVoiceAnchorAndContextSync() -> MacVoiceAnchorProbe {
        let context = ProbeContext.captureCurrent()
        guard !context.isSecureEventInput,
              AccessibilityPermissions.isTrusted(prompt: false),
              let pid = context.frontmostPID,
              pid != selfPID else {
            return MacVoiceAnchorProbe(
                appBundleID: context.frontmostBundleID,
                topicKeys: [],
                contextTerms: [],
                anchorBoundsAppKit: nil,
                isWindowFallback: false
            )
        }

        // Capture short non-concealed clipboard text on main thread (skip password managers / transient copies).
        let safeClipboardText = Self.readNonConcealedClipboardText(maxChars: 1_800)

        return axQueue.sync {
            let deadline = CFAbsoluteTimeGetCurrent() + 0.035 // Hard 35 ms cap so push-to-talk stays instant.
            var rawPieces: [String] = []
            var rawTopicCandidates: [String] = []
            if let appName = context.frontmostAppName, !appName.isEmpty {
                rawPieces.append(appName)
            }

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)

            var focusedWindowElement: AXUIElement?
            var windowTitle: String?
            var windowFrameQuartz: CGRect?
            var focusedWindowRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
               let focusedWindowRef,
               CFGetTypeID(focusedWindowRef) == AXUIElementGetTypeID() {
                let windowElement = unsafeBitCast(focusedWindowRef, to: AXUIElement.self)
                focusedWindowElement = windowElement
                if let title = Self.copyStringAttribute(windowElement, attribute: kAXTitleAttribute as CFString),
                   !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let clipped = String(title.prefix(180))
                    windowTitle = clipped
                    rawPieces.append(clipped)
                }
                if let winRect = Self.copyElementFrame(windowElement),
                   winRect.width >= 120, winRect.height >= 80 {
                    windowFrameQuartz = winRect
                }
            }

            let skipHarvest = SensitiveContextPolicy.shouldSkipContextHarvest(
                bundleID: context.frontmostBundleID,
                windowTitle: windowTitle
            )

            // Harvest open document filename, parent folder, and up to 20 safe sibling filenames (IDE/editor context).
            if !skipHarvest, let windowElement = focusedWindowElement,
               let docAttr = Self.copyStringAttribute(windowElement, attribute: kAXDocumentAttribute as CFString),
               let docURL = URL(string: docAttr), docURL.isFileURL {
                let fileName = docURL.lastPathComponent
                if !SensitiveContextPolicy.isSensitiveFilename(fileName) {
                    rawPieces.append(fileName)
                    let stem = docURL.deletingPathExtension().lastPathComponent
                    if !stem.isEmpty { rawTopicCandidates.append(stem) }
                }
                let parentDir = docURL.deletingLastPathComponent()
                let folderName = parentDir.lastPathComponent
                if !folderName.isEmpty && !SensitiveContextPolicy.isSensitiveFilename(folderName) {
                    rawPieces.append(folderName)
                    rawTopicCandidates.append(folderName)
                }
                if CFAbsoluteTimeGetCurrent() < deadline,
                   let siblings = try? FileManager.default.contentsOfDirectory(atPath: parentDir.path) {
                    var added = 0
                    for name in siblings where !name.hasPrefix(".") && !SensitiveContextPolicy.isSensitiveFilename(name) {
                        rawPieces.append(name)
                        added += 1
                        if added >= 20 { break }
                    }
                }
            }

            var resolvedAnchorAppKit: CGRect?
            var usedWindowFallback = false

            var focusedElement = copyFocusedElement(for: pid)
            if focusedElement == nil {
                if enableWebAccessibilityOnce(pid: pid) {
                    Thread.sleep(forTimeInterval: 0.05)
                    focusedElement = copyFocusedElement(for: pid)
                }
            } else if let initial = focusedElement {
                let initialRole = Self.copyStringAttribute(initial, attribute: kAXRoleAttribute as CFString) ?? ""
                if (initialRole == "AXWebArea" || initialRole == (kAXWindowRole as String) || initialRole == (kAXGroupRole as String)),
                   resolveEditableElement(from: initial, role: initialRole) == nil,
                   enableWebAccessibilityOnce(pid: pid) {
                    Thread.sleep(forTimeInterval: 0.05)
                    if let refreshed = copyFocusedElement(for: pid) {
                        focusedElement = refreshed
                    }
                }
            }

            if let element = focusedElement {
                AXUIElementSetMessagingTimeout(element, 0.25)
                if !isSecureTextElement(element) {
                    let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
                    let editableHost = resolveEditableElement(from: element, role: role)
                    let hostElement = editableHost ?? element

                    if !skipHarvest,
                       let editableHost,
                       !isSecureTextElement(editableHost),
                       let rawValue = Self.copyStringAttribute(editableHost, attribute: kAXValueAttribute as CFString),
                       !rawValue.isEmpty {
                        let nsText = rawValue as NSString
                        let totalLen = nsText.length
                        let caret = Self.copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString)
                            ?? Self.copyRangeAttribute(editableHost, attribute: kAXSelectedTextRangeAttribute as CFString)
                        let anchorCenter = min(max(0, caret?.location ?? totalLen), totalLen)
                        let start = max(0, anchorCenter - 400)
                        let end = min(totalLen, anchorCenter + 400)
                        if end > start {
                            let windowSlice = nsText.substring(with: NSRange(location: start, length: end - start))
                            rawPieces.append(windowSlice)
                        }
                    }

                    // 1. Read exact caret bounds (range or Chromium/Electron text marker).
                    let caretRange = Self.copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString)
                        ?? Self.copyRangeAttribute(hostElement, attribute: kAXSelectedTextRangeAttribute as CFString)
                    let markerRange = Self.copyAnyAttribute(element, attribute: "AXSelectedTextMarkerRange" as CFString)
                        ?? Self.copyAnyAttribute(hostElement, attribute: "AXSelectedTextMarkerRange" as CFString)

                    let rawCaretQuartz = caretRange.flatMap {
                        Self.copyBoundsForRange(element, range: $0) ?? Self.copyBoundsForRange(hostElement, range: $0)
                    } ?? markerRange.flatMap {
                        Self.copyBoundsForTextMarkerRange(element, markerRange: $0)
                            ?? Self.copyBoundsForTextMarkerRange(hostElement, markerRange: $0)
                    }

                    let validCaretQuartz: CGRect? = rawCaretQuartz.flatMap { rect in
                        guard rect.height > 0, (rect.origin.x != 0 || rect.origin.y != 0) else { return nil }
                        if let win = windowFrameQuartz,
                           !win.insetBy(dx: -16, dy: -16).contains(CGPoint(x: rect.midX, y: rect.midY)) {
                            return nil
                        }
                        return rect
                    }

                    // 2. Read focused input box frame (validating it actually sits inside the focused window).
                    let rawInputQuartz = Self.copyElementFrame(hostElement) ?? Self.copyElementFrame(element)
                    let validInputQuartz: CGRect? = rawInputQuartz.flatMap { rect in
                        guard rect.width >= 24, rect.height >= 14 else { return nil }
                        if let win = windowFrameQuartz,
                           !win.insetBy(dx: -16, dy: -16).intersects(rect) {
                            return nil
                        }
                        return rect
                    }

                    let nonInputContainerRoles: Set<String> = [
                        "AXWebArea",
                        kAXWindowRole as String,
                        kAXApplicationRole as String,
                        "AXScrollArea",
                        "AXSplitGroup",
                        "AXToolbar",
                        "AXMenuBar"
                    ]

                    if editableHost != nil {
                        if let inputQuartz = validInputQuartz, inputQuartz.height <= 220 {
                            resolvedAnchorAppKit = Self.convertQuartzRectToAppKit(
                                inputQuartz,
                                primaryScreenHeight: context.primaryScreenHeight
                            )
                        } else if let caretQuartz = validCaretQuartz {
                            resolvedAnchorAppKit = Self.convertQuartzRectToAppKit(
                                caretQuartz,
                                primaryScreenHeight: context.primaryScreenHeight
                            )
                        } else if let inputQuartz = validInputQuartz {
                            let inputAppKit = Self.convertQuartzRectToAppKit(
                                inputQuartz,
                                primaryScreenHeight: context.primaryScreenHeight
                            )
                            resolvedAnchorAppKit = CGRect(
                                x: inputAppKit.minX,
                                y: max(inputAppKit.minY, inputAppKit.maxY - 40),
                                width: inputAppKit.width,
                                height: min(40, inputAppKit.height)
                            )
                        }
                    } else if let caretQuartz = validCaretQuartz {
                        resolvedAnchorAppKit = Self.convertQuartzRectToAppKit(
                            caretQuartz,
                            primaryScreenHeight: context.primaryScreenHeight
                        )
                    } else if let inputQuartz = validInputQuartz,
                              inputQuartz.height <= 220,
                              !nonInputContainerRoles.contains(role) {
                        resolvedAnchorAppKit = Self.convertQuartzRectToAppKit(
                            inputQuartz,
                            primaryScreenHeight: context.primaryScreenHeight
                        )
                    }
                }
            }

            if resolvedAnchorAppKit == nil, let windowFrameQuartz {
                resolvedAnchorAppKit = Self.convertQuartzRectToAppKit(
                    windowFrameQuartz,
                    primaryScreenHeight: context.primaryScreenHeight
                )
                usedWindowFallback = true
            }

            guard !skipHarvest else {
                return MacVoiceAnchorProbe(
                    appBundleID: context.frontmostBundleID,
                    topicKeys: [],
                    contextTerms: [],
                    anchorBoundsAppKit: resolvedAnchorAppKit,
                    isWindowFallback: usedWindowFallback
                )
            }

            // Bounded BFS over visible AX text nodes in the active window (solves empty chat composer blind spot
            // with zero screenshots and zero Screen Recording permission).
            if let windowElement = focusedWindowElement, CFAbsoluteTimeGetCurrent() < deadline {
                let visibleWindowText = Self.collectVisibleWindowText(
                    root: windowElement,
                    deadline: deadline,
                    maxNodes: 140,
                    maxDepth: 8,
                    maxChars: 4_000
                )
                if !visibleWindowText.isEmpty {
                    rawPieces.append(visibleWindowText)
                }
            }

            if let safeClipboardText, !safeClipboardText.isEmpty {
                rawPieces.append(safeClipboardText)
            }

            // Distill raw text immediately in RAM via Apple's on-device NLTagger(.nameType) + structural extractor;
            // raw prose falls out of scope here and is never stored, returned, or uploaded.
            let combinedRaw = rawPieces.joined(separator: "\n")
            let extractedTerms = AppleNaturalLanguageVocabulary.extractTerms(from: combinedRaw, limit: 150)

            if let windowTitle {
                let titleTerms = AppleNaturalLanguageVocabulary.extractTerms(from: windowTitle, limit: 8)
                rawTopicCandidates.append(contentsOf: titleTerms)
            }
            let topicKeys = VocabularyContext.normalizeKeys(rawTopicCandidates, limit: 10)

            return MacVoiceAnchorProbe(
                appBundleID: context.frontmostBundleID,
                topicKeys: topicKeys,
                contextTerms: extractedTerms,
                anchorBoundsAppKit: resolvedAnchorAppKit,
                isWindowFallback: usedWindowFallback
            )
        }
    }

    /// Read-only snapshot of the currently focused editable field (bounded to 8,000 chars)
    /// used strictly in RAM by `PostDictationEditLearner` to observe localized post-dictation corrections.
    @MainActor
    func readFocusedEditableTextSync(expectedPID: pid_t) -> String? {
        let context = ProbeContext.captureCurrent()
        guard !context.isSecureEventInput,
              AccessibilityPermissions.isTrusted(prompt: false),
              let pid = context.frontmostPID,
              pid == expectedPID,
              pid != selfPID,
              !SensitiveContextPolicy.shouldSkipContextHarvest(bundleID: context.frontmostBundleID, windowTitle: nil) else {
            return nil
        }

        return axQueue.sync {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.2)
            var focusedWindowRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
               let focusedWindowRef,
               CFGetTypeID(focusedWindowRef) == AXUIElementGetTypeID() {
                let windowElement = unsafeBitCast(focusedWindowRef, to: AXUIElement.self)
                let title = Self.copyStringAttribute(windowElement, attribute: kAXTitleAttribute as CFString)
                if SensitiveContextPolicy.shouldSkipContextHarvest(bundleID: context.frontmostBundleID, windowTitle: title) {
                    return nil
                }
            }

            guard let element = copyFocusedElement(for: pid),
                  !isSecureTextElement(element) else {
                return nil
            }
            let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
            guard let editableHost = resolveEditableElement(from: element, role: role),
                  !isSecureTextElement(editableHost),
                  let rawValue = Self.copyStringAttribute(editableHost, attribute: kAXValueAttribute as CFString),
                  !rawValue.isEmpty else {
                return nil
            }
            return rawValue.count > 8_000 ? String(rawValue.suffix(8_000)) : rawValue
        }
    }

    @MainActor
    private static func readNonConcealedClipboardText(maxChars: Int) -> String? {
        let pb = NSPasteboard.general
        let sensitiveTypes: Set<String> = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword"
        ]
        if let types = pb.types, types.contains(where: { sensitiveTypes.contains($0.rawValue) }) {
            return nil
        }
        guard let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty,
              str.count <= maxChars else {
            return nil
        }
        return str
    }

    private static func collectVisibleWindowText(
        root: AXUIElement,
        deadline: CFAbsoluteTime,
        maxNodes: Int,
        maxDepth: Int,
        maxChars: Int
    ) -> String {
        let skippedRoles: Set<String> = [
            "AXMenuBar", "AXMenu", "AXScrollBar", "AXSplitter", "AXGrowArea", "AXImage", "AXSecureTextField"
        ]
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var head = 0
        var visited = 0
        var chunks: [String] = []
        var totalChars = 0

        while head < queue.count && visited < maxNodes && totalChars < maxChars && CFAbsoluteTimeGetCurrent() < deadline {
            let current = queue[head]
            head += 1
            visited += 1

            let role = copyStringAttribute(current.element, attribute: kAXRoleAttribute as CFString) ?? ""
            if skippedRoles.contains(role) { continue }
            let subrole = copyStringAttribute(current.element, attribute: kAXSubroleAttribute as CFString) ?? ""
            if subrole == (kAXSecureTextFieldSubrole as String) { continue }

            // Collect readable visible text from static text, headings, text areas, links, and list cells.
            if role == (kAXStaticTextRole as String) || role == (kAXTextAreaRole as String) || role == (kAXTextFieldRole as String) {
                if let val = copyStringAttribute(current.element, attribute: kAXValueAttribute as CFString) {
                    let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.count >= 2 {
                        let remaining = maxChars - totalChars
                        let piece = trimmed.count > min(remaining, 320) ? String(trimmed.prefix(min(remaining, 320))) : trimmed
                        chunks.append(piece)
                        totalChars += piece.count
                    }
                }
            } else if role == "AXHeading" || role == "AXLink" || role == "AXButton" || role == "AXTab" {
                if let title = copyStringAttribute(current.element, attribute: kAXTitleAttribute as CFString) {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.count >= 2 && trimmed.count <= 80 {
                        let remaining = maxChars - totalChars
                        let piece = trimmed.count > remaining ? String(trimmed.prefix(remaining)) : trimmed
                        chunks.append(piece)
                        totalChars += piece.count
                    }
                }
            }

            if current.depth < maxDepth && totalChars < maxChars && CFAbsoluteTimeGetCurrent() < deadline {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(current.element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    // Take at most 24 children per container so wide DOM tables don't starve the BFS budget.
                    for child in children.prefix(24) {
                        queue.append((child, current.depth + 1))
                        if queue.count >= maxNodes * 2 { break }
                    }
                }
            }
        }

        return chunks.joined(separator: "\n")
    }

    private func handleActivatedApp(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        if pid == selfPID {
            return
        }
        let bundleID = app.bundleIdentifier
        let bundleURL = app.bundleURL
        detachObserver()

        guard AccessibilityPermissions.isTrusted(prompt: false) else {
            DispatchQueue.main.async { [weak self] in
                self?.deliverSnapshot(nil)
            }
            return
        }

        if Self.shouldProactivelyEnableWebAccessibility(bundleID: bundleID, bundleURL: bundleURL) {
            axQueue.async { [weak self] in
                self?.enableWebAccessibilityOnce(pid: pid)
            }
            // Give Electron/Chromium a beat to materialize its AX tree on first activation.
            scheduleRefresh(delayMilliseconds: 220)
        } else {
            scheduleRefresh(delayMilliseconds: 90)
        }

        attachObserver(to: pid)
    }

    static func shouldProactivelyEnableWebAccessibility(bundleID: String?, bundleURL: URL?) -> Bool {
        if let bundleID {
            if chromiumBundleIDs.contains(bundleID) {
                return true
            }
            let lower = bundleID.lowercased()
            let knownWebHints = [
                "antigravity", "electron", "chromium", "chrome", "cursor", "windsurf",
                "claude", "linear", "figma", "notion", "obsidian", "slack", "discord",
                "vscode", "chatgpt", "feishu", "lark", "arc"
            ]
            if knownWebHints.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        if let bundleURL {
            let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
            let electronFramework = frameworks.appendingPathComponent("Electron Framework.framework")
            let cefFramework = frameworks.appendingPathComponent("Chromium Embedded Framework.framework")
            let fm = FileManager.default
            if fm.fileExists(atPath: electronFramework.path) || fm.fileExists(atPath: cefFramework.path) {
                return true
            }
        }
        return false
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

    @discardableResult
    private func enableWebAccessibilityOnce(pid: pid_t) -> Bool {
        guard !enabledAXPIDs.contains(pid) else { return false }
        enabledAXPIDs.insert(pid)
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.4)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return true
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
            if enableWebAccessibilityOnce(pid: pid) {
                scheduleRefresh(delayMilliseconds: 200)
            }
            return .noFocusedElement(appName: context.frontmostAppName)
        }
        AXUIElementSetMessagingTimeout(element, 0.4)

        // Password field check via AXSubrole (element or immediate ancestors).
        if isSecureTextElement(element) {
            return .secureField
        }

        let role = Self.copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        if role == "AXWebArea" || role == (kAXGroupRole as String) || role == (kAXWindowRole as String) {
            if enableWebAccessibilityOnce(pid: pid) {
                scheduleRefresh(delayMilliseconds: 200)
            }
        }

        // Ensure target element is strictly an editable text input box (rejects read-only webpages,
        // links, static text, disabled/readonly inputs, non-text ARIA widgets, and read-only NSTextView).
        guard let editableHost = resolveEditableElement(from: element, role: role) else {
            if enableWebAccessibilityOnce(pid: pid) {
                scheduleRefresh(delayMilliseconds: 200)
            }
            return .notEditable(role: role)
        }

        // Read selection range, direct element-scoped `AXSelectedText`, and web `AXSelectedTextMarkerRange`.
        // IMPORTANT: In Chromium (`browser_accessibility_cocoa.mm`), `AXSelectedText` checks
        // `HasVisibleCaretOrSelection()` (element-scoped), whereas `AXSelectedTextMarkerRange` returns the
        // ENTIRE webpage's selection (`GetUnignoredSelection()`) even when DOM focus remains on a search box
        // `<textarea>` while the user highlights a read-only Google Search result link below it.
        // We therefore map BOTH marker endpoints back to their owning DOM elements via `AXUIElementForTextMarker`
        // and reject unless the actual selection endpoints live inside editable input box(es).
        let rawRange = Self.copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString)
            ?? Self.copyRangeAttribute(editableHost, attribute: kAXSelectedTextRangeAttribute as CFString)
        let effectiveRange: CFRange? = (rawRange?.length ?? 0) > 0 ? rawRange : nil

        let directSelectedText = Self.nonEmptyDirectSelectedText(from: element)
            ?? Self.nonEmptyDirectSelectedText(from: editableHost)

        let markerRange = Self.copyAnyAttribute(element, attribute: "AXSelectedTextMarkerRange" as CFString)
            ?? Self.copyAnyAttribute(editableHost, attribute: "AXSelectedTextMarkerRange" as CFString)

        var verifiedMarkerHost: AXUIElement?
        var rejectedMarkerRole: String?
        let startEndpointEditable: Bool?
        let endEndpointEditable: Bool?

        if let markerRange,
           let endpoints = Self.copyTextMarkerEndpoints(
               from: markerRange,
               element: element,
               fallbackHost: editableHost
           ) {
            let startElement = Self.copyElementForTextMarker(element, marker: endpoints.start)
                ?? Self.copyElementForTextMarker(editableHost, marker: endpoints.start)
            let endElement = Self.copyElementForTextMarker(element, marker: endpoints.end)
                ?? Self.copyElementForTextMarker(editableHost, marker: endpoints.end)

            if let startElement {
                AXUIElementSetMessagingTimeout(startElement, 0.25)
                if isSecureTextElement(startElement) {
                    return .secureField
                }
                let startRole = Self.copyStringAttribute(startElement, attribute: kAXRoleAttribute as CFString) ?? ""
                if let resolvedStart = resolveEditableElement(from: startElement, role: startRole) {
                    startEndpointEditable = true
                    verifiedMarkerHost = resolvedStart
                } else {
                    startEndpointEditable = false
                    rejectedMarkerRole = startRole
                }
            } else {
                startEndpointEditable = nil
            }

            if let endElement {
                AXUIElementSetMessagingTimeout(endElement, 0.25)
                if isSecureTextElement(endElement) {
                    return .secureField
                }
                let endRole = Self.copyStringAttribute(endElement, attribute: kAXRoleAttribute as CFString) ?? ""
                if resolveEditableElement(from: endElement, role: endRole) != nil {
                    endEndpointEditable = true
                } else {
                    endEndpointEditable = false
                    rejectedMarkerRole = rejectedMarkerRole ?? endRole
                }
            } else {
                endEndpointEditable = nil
            }
        } else {
            startEndpointEditable = nil
            endEndpointEditable = nil
        }

        let ownership = AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
            hasDirectSelectedText: directSelectedText != nil,
            hasMarkerRange: markerRange != nil,
            startEndpointEditable: startEndpointEditable,
            endEndpointEditable: endEndpointEditable
        )

        let rawSelectedText: String?
        switch ownership {
        case .rejected:
            return .notEditable(role: rejectedMarkerRole ?? role)
        case .verifiedEditable:
            rawSelectedText = directSelectedText
                ?? markerRange.flatMap {
                    Self.nonEmptyMarkerSelectedText(from: element, markerRange: $0)
                        ?? Self.nonEmptyMarkerSelectedText(from: editableHost, markerRange: $0)
                }
        case .allowDirectTextOnly:
            rawSelectedText = directSelectedText
        }

        guard let selectedText = rawSelectedText,
              !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .noSelection
        }

        let resolvedHost = verifiedMarkerHost ?? editableHost

        // Compute a local-only SHA-256 digest of the field value for staleness verification (never transmitted).
        let valueString = Self.copyStringAttribute(resolvedHost, attribute: kAXValueAttribute as CFString)
            ?? Self.copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
        let valueDigest = SelectionAnchor.localDigest(valueString)

        // Prefer exact selection bounds (range or verified marker range). Avoid huge whole-editor element frames so
        // FloatingPanelController falls back to mouse location right beside the highlighted text.
        let exactBoundsQuartz = effectiveRange.flatMap {
            Self.copyBoundsForRange(element, range: $0) ?? Self.copyBoundsForRange(resolvedHost, range: $0)
        } ?? (ownership == .verifiedEditable ? markerRange : nil).flatMap {
            Self.copyBoundsForTextMarkerRange(element, markerRange: $0)
                ?? Self.copyBoundsForTextMarkerRange(resolvedHost, markerRange: $0)
        }

        let boundsAppKit: CGRect?
        if let exactBoundsQuartz {
            boundsAppKit = Self.convertQuartzRectToAppKit(exactBoundsQuartz, primaryScreenHeight: context.primaryScreenHeight)
        } else if let frame = Self.copyElementFrame(resolvedHost) ?? Self.copyElementFrame(element), frame.height <= 96 {
            // Single-line and compact chat composer inputs have an accurate frame right around the highlighted text.
            boundsAppKit = Self.convertQuartzRectToAppKit(frame, primaryScreenHeight: context.primaryScreenHeight)
        } else {
            boundsAppKit = nil
        }

        return .found(
            MacSelectionSnapshot(
                pid: pid,
                bundleIdentifier: context.frontmostBundleID,
                element: resolvedHost,
                selectedRange: effectiveRange,
                markerRangeHash: nil,
                selectedText: selectedText,
                valueDigest: valueDigest,
                selectionBoundsAppKit: boundsAppKit
            )
        )
    }

    private static func nonEmptyDirectSelectedText(from element: AXUIElement) -> String? {
        if let direct = copyStringAttribute(element, attribute: kAXSelectedTextAttribute as CFString),
           !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return direct
        }
        return nil
    }

    private static func nonEmptyMarkerSelectedText(from element: AXUIElement, markerRange: CFTypeRef) -> String? {
        if let fromMarker = copyStringForTextMarkerRange(element, markerRange: markerRange),
           !fromMarker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fromMarker
        }
        return nil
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
            return Self.resolveFocusedLeaf(from: unsafeBitCast(focusedRef, to: AXUIElement.self))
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
        return Self.resolveFocusedLeaf(from: sysElement)
    }

    /// Follows explicit `kAXFocusedUIElementAttribute` hops on container proxies (e.g. `WKWebView`
    /// remote `AXWebArea` focus proxies) without ever descending into arbitrary children.
    private static func resolveFocusedLeaf(from element: AXUIElement) -> AXUIElement {
        let containerRoles: Set<String> = [
            "AXWebArea",
            kAXScrollAreaRole as String,
            kAXGroupRole as String,
            kAXSplitGroupRole as String
        ]
        var current = element
        var visited: [AXUIElement] = [element]
        for _ in 0..<6 {
            let role = copyStringAttribute(current, attribute: kAXRoleAttribute as CFString) ?? ""
            guard containerRoles.contains(role),
                  let next = copyElementAttribute(current, attribute: kAXFocusedUIElementAttribute as CFString),
                  !visited.contains(where: { CFEqual($0, next) }) else {
                break
            }
            visited.append(next)
            current = next
        }
        return current
    }

    private func isSecureTextElement(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<5 {
            guard let node = current else { break }
            if Self.isProtectedNode(node) {
                return true
            }
            current = Self.copyElementAttribute(node, attribute: kAXParentAttribute as CFString)
        }
        return false
    }

    private static func isProtectedNode(_ node: AXUIElement) -> Bool {
        if let subrole = copyStringAttribute(node, attribute: kAXSubroleAttribute as CFString),
           subrole == (kAXSecureTextFieldSubrole as String) {
            return true
        }
        if copyBoolAttribute(node, attribute: "AXProtectedContent" as CFString) == true
            || copyBoolAttribute(node, attribute: "AXContainsProtectedContent" as CFString) == true {
            return true
        }
        return false
    }

    private func isEditableElement(_ element: AXUIElement, role: String) -> Bool {
        resolveEditableElement(from: element, role: role) != nil
    }

    /// Resolves the editable host element for `element` (returning `element` itself or its nearest
    /// validated editable ancestor up to 6 levels up for Chromium/WebKit `contenteditable` editors).
    /// Strictly returns `nil` for read-only webpages, links, static text, disabled/readonly inputs,
    /// non-text ARIA widgets, and read-only native `NSTextView`/`NSTextField` controls.
    func resolveEditableElement(from element: AXUIElement, role: String) -> AXUIElement? {
        guard !isSecureTextElement(element) else {
            return nil
        }

        let (snapshot, editableAncestor) = Self.readEditabilitySnapshot(for: element, knownRole: role)
        if AXEditabilityEvaluator.isHardBlocked(snapshot) {
            return nil
        }
        if AXEditabilityEvaluator.isDirectlyEditable(snapshot) {
            return element
        }

        // Check WebKit/Chromium editable-ancestor relations, strictly validating the resolved ancestor.
        var ancestorCandidates: [AXUIElement] = []
        if let editableAncestor, !CFEqual(editableAncestor, element) {
            ancestorCandidates.append(editableAncestor)
        }
        if let highestEditable = Self.copyElementAttribute(element, attribute: "AXHighestEditableAncestor" as CFString),
           !CFEqual(highestEditable, element),
           !ancestorCandidates.contains(where: { CFEqual($0, highestEditable) }) {
            ancestorCandidates.append(highestEditable)
        }
        for candidate in ancestorCandidates {
            if isValidatedEditableHost(candidate) {
                return candidate
            }
        }

        var parent = Self.copyElementAttribute(element, attribute: kAXParentAttribute as CFString)
        for _ in 0..<6 {
            guard let node = parent else { break }
            let parentRole = Self.copyStringAttribute(node, attribute: kAXRoleAttribute as CFString) ?? ""
            if parentRole == (kAXWindowRole as String) || parentRole == (kAXApplicationRole as String) {
                break
            }
            if isValidatedEditableHost(node, knownRole: parentRole) {
                return node
            }
            if parentRole == "AXWebArea" {
                break
            }
            parent = Self.copyElementAttribute(node, attribute: kAXParentAttribute as CFString)
        }

        return nil
    }

    private func isValidatedEditableHost(_ node: AXUIElement, knownRole: String? = nil) -> Bool {
        guard !isSecureTextElement(node) else {
            return false
        }
        let (snapshot, _) = Self.readEditabilitySnapshot(for: node, knownRole: knownRole)
        return AXEditabilityEvaluator.isDirectlyEditable(snapshot)
    }

    static func readEditabilitySnapshot(
        for node: AXUIElement,
        knownRole: String? = nil
    ) -> (snapshot: AXNodeEditabilitySnapshot, editableAncestor: AXUIElement?) {
        let role = knownRole ?? (copyStringAttribute(node, attribute: kAXRoleAttribute as CFString) ?? "")
        let subrole = copyStringAttribute(node, attribute: kAXSubroleAttribute as CFString)
        let isProtected = (subrole == (kAXSecureTextFieldSubrole as String))
            || copyBoolAttribute(node, attribute: "AXProtectedContent" as CFString) == true
            || copyBoolAttribute(node, attribute: "AXContainsProtectedContent" as CFString) == true
        let isEnabled = copyBoolAttribute(node, attribute: kAXEnabledAttribute as CFString)
        let isReadOnly = copyBoolAttribute(node, attribute: "AXReadOnly" as CFString)

        let axEditable = copyBoolAttribute(node, attribute: "AXEditable" as CFString)
        let axIsEditable = copyBoolAttribute(node, attribute: "AXIsEditable" as CFString)
        let isEditableAttribute: Bool?
        if axEditable == false || axIsEditable == false {
            isEditableAttribute = false
        } else {
            isEditableAttribute = axEditable ?? axIsEditable
        }

        let editableAncestor = copyElementAttribute(node, attribute: "AXEditableAncestor" as CFString)

        // Skip expensive cross-process setter & DOM probes on hard-blocked nodes or non-input roles
        // (such as `AXLink`, `AXStaticText`, `AXHeading`, `AXButton`, `AXTable`, `AXList`, `AXImage`).
        let isCandidateContainerRole = AXEditabilityEvaluator.primaryTextInputRoles.contains(role)
            || role == "AXWebArea"
            || role == (kAXGroupRole as String)

        let hardBlocked = isProtected
            || isEnabled == false
            || isReadOnly == true
            || isEditableAttribute == false

        guard isCandidateContainerRole && !hardBlocked else {
            return (
                AXNodeEditabilitySnapshot(
                    role: role,
                    subrole: subrole,
                    isEnabled: isEnabled,
                    isReadOnly: isReadOnly,
                    isEditableAttribute: isEditableAttribute,
                    isProtectedContent: isProtected,
                    hasEditableAncestor: editableAncestor != nil,
                    isWebElement: editableAncestor != nil
                ),
                editableAncestor
            )
        }

        let canSetValue = isAttributeSettable(node, attribute: kAXValueAttribute as CFString)
        let canSetSelectedText = isAttributeSettable(node, attribute: kAXSelectedTextAttribute as CFString)
        let canSetSelectedTextRange = isAttributeSettable(node, attribute: kAXSelectedTextRangeAttribute as CFString)

        // Only probe DOM markers when `AXValue` is not settable and `AXEditableAncestor` wasn't present,
        // avoiding extra IPC on normal AppKit inputs and editable web `<input>`/`<textarea>` controls.
        let isWebElement: Bool
        if editableAncestor != nil || role == "AXWebArea" {
            isWebElement = true
        } else if !canSetValue && isEditableAttribute != true {
            isWebElement = copyAnyAttribute(node, attribute: "AXDOMIdentifier" as CFString) != nil
                || copyAnyAttribute(node, attribute: "AXDOMClassList" as CFString) != nil
        } else {
            isWebElement = false
        }

        return (
            AXNodeEditabilitySnapshot(
                role: role,
                subrole: subrole,
                isEnabled: isEnabled,
                isReadOnly: isReadOnly,
                isEditableAttribute: isEditableAttribute,
                isProtectedContent: isProtected,
                canSetValue: canSetValue,
                canSetSelectedText: canSetSelectedText,
                canSetSelectedTextRange: canSetSelectedTextRange,
                hasEditableAncestor: editableAncestor != nil,
                isWebElement: isWebElement
            ),
            editableAncestor
        )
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

    private static func copyTextMarkerEndpoints(
        from markerRange: CFTypeRef,
        element: AXUIElement,
        fallbackHost: AXUIElement
    ) -> (start: CFTypeRef, end: CFTypeRef)? {
        if CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID() {
            let typedRange = unsafeBitCast(markerRange, to: AXTextMarkerRange.self)
            let start = AXTextMarkerRangeCopyStartMarker(typedRange)
            let end = AXTextMarkerRangeCopyEndMarker(typedRange)
            return (start, end)
        }

        // Parameterized query for engines exposing marker endpoints via WebKit/Chromium attributes.
        let start = copyParameterizedAttribute(
            element,
            attribute: "AXStartTextMarkerForTextMarkerRange" as CFString,
            parameter: markerRange
        ) ?? copyParameterizedAttribute(
            fallbackHost,
            attribute: "AXStartTextMarkerForTextMarkerRange" as CFString,
            parameter: markerRange
        )
        let end = copyParameterizedAttribute(
            element,
            attribute: "AXEndTextMarkerForTextMarkerRange" as CFString,
            parameter: markerRange
        ) ?? copyParameterizedAttribute(
            fallbackHost,
            attribute: "AXEndTextMarkerForTextMarkerRange" as CFString,
            parameter: markerRange
        )
        guard let start, let end else { return nil }
        return (start, end)
    }

    private static func copyElementForTextMarker(_ element: AXUIElement, marker: CFTypeRef) -> AXUIElement? {
        guard let out = copyParameterizedAttribute(
            element,
            attribute: "AXUIElementForTextMarker" as CFString,
            parameter: marker
        ),
        CFGetTypeID(out) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(out, to: AXUIElement.self)
    }

    private static func copyParameterizedAttribute(
        _ element: AXUIElement,
        attribute: CFString,
        parameter: CFTypeRef
    ) -> CFTypeRef? {
        var out: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element, attribute, parameter, &out)
        guard status == .success else { return nil }
        return out
    }

    private static func copyStringForTextMarkerRange(_ element: AXUIElement, markerRange: CFTypeRef) -> String? {
        copyParameterizedAttribute(
            element,
            attribute: "AXStringForTextMarkerRange" as CFString,
            parameter: markerRange
        ) as? String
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
