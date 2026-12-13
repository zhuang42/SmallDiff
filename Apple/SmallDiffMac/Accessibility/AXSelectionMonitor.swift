import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import SmallDiffCore

struct MacSelectionSnapshot {
    let pid: pid_t
    let bundleIdentifier: String?
    let element: AXUIElement
    let selectedRange: CFRange
    let selectedText: String
    let valueDigest: String?
    let selectionBoundsAppKit: CGRect?

    func toAnchor() -> SelectionAnchor {
        SelectionAnchor(
            sourceID: "\(pid):\(CFHash(element))",
            selectedText: selectedText,
            rangeLocation: selectedRange.location,
            rangeLength: selectedRange.length,
            contextDigest: valueDigest
        )
    }

    func matchesElementAndSelection(_ other: MacSelectionSnapshot) -> Bool {
        pid == other.pid
            && CFEqual(element, other.element)
            && selectedRange.location == other.selectedRange.location
            && selectedRange.length == other.selectedRange.length
            && selectedText == other.selectedText
            && valueDigest == other.valueDigest
    }
}

/// Observes focused editable text selections across macOS apps (targeting TextEdit and Chrome `<textarea>`)
/// using Accessibility API notifications with a dedicated serial queue and messaging timeout.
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
        "md.obsidian"
    ]

    private static let editableRoles: Set<String> = [
        kAXTextAreaRole as String,
        kAXTextFieldRole as String,
        kAXComboBoxRole as String,
        "AXSearchField"
    ]

    var onSnapshotChanged: ((MacSelectionSnapshot?) -> Void)?

    private let axQueue = DispatchQueue(label: "com.smalldiff.ax.monitor", qos: .userInteractive)
    private var workspaceObserver: NSObjectProtocol?
    private var mouseUpMonitor: Any?
    private var keyUpMonitor: Any?
    private var currentObserver: AXObserver?
    private var currentObservedPID: pid_t = 0
    private var isStarted = false
    private var appNapActivity: NSObjectProtocol?
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    deinit {
        stop()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        // Prevent macOS App Nap from throttling our LSUIElement menu-bar app's AX/event monitors.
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

        // Catch drag-selections and Shift+Arrow selections in webviews (e.g., Chrome textarea)
        // where AXSelectedTextChanged can occasionally be coalesced or delayed.
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.scheduleRefresh(delayMilliseconds: 60)
        }
        keyUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyUp]) { [weak self] _ in
            self?.scheduleRefresh(delayMilliseconds: 60)
        }

        if let frontmost = NSWorkspace.shared.frontmostApplication {
            handleActivatedApp(frontmost)
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false

        if let appNapActivity {
            ProcessInfo.processInfo.endActivity(appNapActivity)
            self.appNapActivity = nil
        }

        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
            self.mouseUpMonitor = nil
        }
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
            self.keyUpMonitor = nil
        }
        detachObserver()
    }

    func refreshNow() {
        scheduleRefresh(delayMilliseconds: 0)
    }

    /// Synchronous snapshot capture used for atomic pre-flight verification immediately before replacement.
    func captureCurrentSnapshotSync() -> MacSelectionSnapshot? {
        axQueue.sync {
            Self.readFocusedSelectionSnapshot(selfPID: selfPID)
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
                self?.onSnapshotChanged?(nil)
            }
            return
        }

        if let bundleID, Self.chromiumBundleIDs.contains(bundleID) {
            axQueue.async {
                Self.enableChromiumAccessibility(pid: pid)
            }
        }

        attachObserver(to: pid)
        scheduleRefresh(delayMilliseconds: 80)
    }

    private func attachObserver(to pid: pid_t) {
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<AXSelectionMonitor>.fromOpaque(refcon).takeUnretainedValue()
            monitor.scheduleRefresh(delayMilliseconds: 40)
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

    private func detachObserver() {
        guard let observer = currentObserver else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        currentObserver = nil
        currentObservedPID = 0
    }

    private func scheduleRefresh(delayMilliseconds: Int) {
        let work = { [weak self] in
            guard let self else { return }
            let snapshot = Self.readFocusedSelectionSnapshot(selfPID: self.selfPID)
            DispatchQueue.main.async { [weak self] in
                self?.onSnapshotChanged?(snapshot)
            }
        }
        if delayMilliseconds <= 0 {
            axQueue.async(execute: work)
        } else {
            axQueue.asyncAfter(deadline: .now() + .milliseconds(delayMilliseconds), execute: work)
        }
    }

    // MARK: - Low-level AX Inspection

    private static func enableChromiumAccessibility(pid: pid_t) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.4)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func readFocusedSelectionSnapshot(selfPID: pid_t) -> MacSelectionSnapshot? {
        guard AccessibilityPermissions.isTrusted(prompt: false) else {
            return nil
        }

        // Hard guard: never read or act while Secure Event Input is active (passwords, Keychain prompts).
        if IsSecureEventInputEnabled() {
            return nil
        }

        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        let pid = frontmost.processIdentifier
        if pid == selfPID {
            return nil
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.4)

        var focusedRef: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusStatus == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let element = unsafeBitCast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 0.4)

        // Password field check via AXSubrole.
        if let subrole = copyStringAttribute(element, attribute: kAXSubroleAttribute as CFString),
           subrole == (kAXSecureTextFieldSubrole as String) {
            return nil
        }

        // Ensure target element is an editable text input (exclude static/read-only web text).
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        let canSetSelectedText = isAttributeSettable(element, attribute: kAXSelectedTextAttribute as CFString)
        let canSetValue = isAttributeSettable(element, attribute: kAXValueAttribute as CFString)
        let isMarkedEditable = copyBoolAttribute(element, attribute: "AXEditable" as CFString) == true
        let isEditableRole = editableRoles.contains(role)
        guard (isEditableRole && (canSetSelectedText || canSetValue)) || canSetSelectedText || isMarkedEditable else {
            return nil
        }

        // Read selection range and selected text ONLY (never process full text when nothing is selected).
        guard let selectedRange = copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute as CFString),
              selectedRange.length > 0 else {
            return nil
        }

        guard let selectedText = copyStringAttribute(element, attribute: kAXSelectedTextAttribute as CFString),
              !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        // Compute a local-only SHA-256 digest of the field value for staleness verification (never transmitted).
        let valueDigest = SelectionAnchor.localDigest(
            copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
        )

        let boundsAppKit = copyBoundsForRange(element, range: selectedRange)
            .map(convertQuartzRectToAppKit)
            ?? copyElementFrame(element).map(convertQuartzRectToAppKit)

        return MacSelectionSnapshot(
            pid: pid,
            bundleIdentifier: frontmost.bundleIdentifier,
            element: element,
            selectedRange: selectedRange,
            selectedText: selectedText,
            valueDigest: valueDigest,
            selectionBoundsAppKit: boundsAppKit
        )
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func copyBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? Bool
    }

    private static func isAttributeSettable(_ element: AXUIElement, attribute: CFString) -> Bool {
        var settable: DarwinBoolean = false
        let status = AXUIElementIsAttributeSettable(element, attribute, &settable)
        return status == .success && settable.boolValue
    }

    private static func copyRangeAttribute(_ element: AXUIElement, attribute: CFString) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value,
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

    private static func copyElementFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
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
    static func convertQuartzRectToAppKit(_ quartzRect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(
            x: quartzRect.origin.x,
            y: primaryHeight - quartzRect.origin.y - quartzRect.height,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }
}
