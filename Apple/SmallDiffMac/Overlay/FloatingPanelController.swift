import AppKit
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

/// Intercepts bare Return, Escape, D (Diff), and N (Native/Minimal toggle) ONLY while the SmallDiff preview panel is visible.
/// Prevents keys from leaking into the host app while previewing.
private final class PreviewKeyInterceptor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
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
            let disallowedModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
            if !flags.intersection(disallowedModifiers).isEmpty {
                return Unmanaged.passUnretained(event)
            }

            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if keyCode == kVK_Escape {
                DispatchQueue.main.async { interceptor.onEscape() }
                return nil
            }
            if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                DispatchQueue.main.async { interceptor.onEnter() }
                return nil
            }
            if keyCode == kVK_ANSI_D && !flags.contains(.maskShift) {
                DispatchQueue.main.async { interceptor.onToggleDiff() }
                return nil
            }
            if keyCode == kVK_ANSI_N && !flags.contains(.maskShift) {
                DispatchQueue.main.async { interceptor.onToggleStyle() }
                return nil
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

@MainActor
final class FloatingPanelController {
    private let session: RefineSessionController
    private let monitor: AXSelectionMonitor
    private let replacer: MacTextReplacer
    private let activeModelLabelProvider: () -> String

    private var pillPanel: NonActivatingPanel?
    private var pillHostingView: FirstMouseHostingView<RefinePillView>?
    private var previewPanel: NonActivatingPanel?
    private var previewHostingView: FirstMouseHostingView<PreviewPopoverView>?
    private var toastPanel: NonActivatingPanel?
    private var toastHideWorkItem: DispatchWorkItem?
    private var keyInterceptor: PreviewKeyInterceptor?

    private var latestSnapshot: MacSelectionSnapshot?
    private var capturedSnapshot: MacSelectionSnapshot?

    init(
        session: RefineSessionController,
        monitor: AXSelectionMonitor,
        replacer: MacTextReplacer = MacTextReplacer(),
        activeModelLabelProvider: @escaping () -> String = { "" }
    ) {
        self.session = session
        self.monitor = monitor
        self.replacer = replacer
        self.activeModelLabelProvider = activeModelLabelProvider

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
        self.monitor.onSnapshotChanged = { [weak self] snapshot in
            self?.handleSelectionSnapshot(snapshot)
        }
    }

    func start() {
        monitor.start()
    }

    func stop() {
        monitor.stop()
        dismissAll()
    }

    func dismissAll() {
        session.dismiss()
        hidePill()
        hidePreview()
        hideToast()
        capturedSnapshot = nil
    }

    /// Invoked by global shortcut (`Option + Shift + R`) or menu bar "Refine Selection Now".
    /// If no text is highlighted, safely grabs the current sentence around the cursor when supported.
    func triggerRefineFromHotkey() {
        guard !session.state.isLoading else { return }
        let probe = monitor.probeCurrentSelectionOrSentenceSync()
        if let snapshot = probe.snapshot ?? latestSnapshot {
            latestSnapshot = snapshot
            triggerRefine()
            return
        }
        if let hint = probe.userHint {
            showToast(hint)
        }
    }

    // MARK: - Selection Handling

    private func handleSelectionSnapshot(_ snapshot: MacSelectionSnapshot?) {
        latestSnapshot = snapshot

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

    // MARK: - Actions

    private func triggerRefine() {
        guard let snapshot = latestSnapshot ?? monitor.captureCurrentSnapshotSync() else {
            hidePill()
            return
        }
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
            session.didCompleteReplacement()
            capturedSnapshot = nil
            hidePreview()
            hidePill()
        } catch {
            session.notifySelectionChanged(currentAnchor: nil)
        }
    }

    private func handleEnterKey() {
        switch session.state {
        case .preview(_, let outcome, _, _):
            if session.state.canReplace {
                performReplace()
            } else if case .looksGood = outcome {
                cancelSession()
            }
        case .awaitingExternalConsent:
            approveExternalConsent()
        default:
            // Consume Enter without passing through to host app.
            break
        }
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
        session.cancel()
        capturedSnapshot = nil
        hidePreview()
    }

    // MARK: - Panel Rendering & Positioning

    private func handleSessionStateChange(_ state: RefineSessionState) {
        if !state.isVisible {
            hidePreview()
            if let snapshot = latestSnapshot {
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
                self?.triggerRefine()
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
            let origin = panelOrigin(near: selectionBounds, size: fittingSize, preferAbove: false)
            panel.setFrame(NSRect(origin: origin, size: fittingSize), display: true)
            panel.orderFrontRegardless()
        } else {
            let hosting = FirstMouseHostingView(rootView: rootView)
            hosting.layoutSubtreeIfNeeded()
            let fittingSize = hosting.fittingSize
            let origin = panelOrigin(near: selectionBounds, size: fittingSize, preferAbove: false)
            let panel = NonActivatingPanel(contentRect: NSRect(origin: origin, size: fittingSize))
            hosting.frame = NSRect(origin: .zero, size: fittingSize)
            panel.contentView = hosting
            panel.orderFrontRegardless()
            previewHostingView = hosting
            previewPanel = panel
        }

        if keyInterceptor == nil {
            keyInterceptor = PreviewKeyInterceptor(
                onEnter: { [weak self] in self?.handleEnterKey() },
                onEscape: { [weak self] in self?.cancelSession() },
                onToggleDiff: { [weak self] in self?.session.toggleDiff() },
                onToggleStyle: { [weak self] in self?.toggleStyleFromKeyboard() }
            )
        }
        keyInterceptor?.start()
    }

    private func hidePreview() {
        keyInterceptor?.stop()
        previewPanel?.orderOut(nil)
    }

    private func showToast(_ message: String) {
        toastHideWorkItem?.cancel()
        let hosting = NSHostingView(rootView: StatusToastHUDView(message: message))
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let origin = panelOrigin(near: nil, size: size, preferAbove: true)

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
