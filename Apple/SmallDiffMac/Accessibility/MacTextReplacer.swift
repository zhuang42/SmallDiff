import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum MacReplaceError: Error, LocalizedError, Equatable {
    case selectionChanged
    case secureFieldBlocked
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .selectionChanged:
            return "Selection changed. Please re-select the text before replacing."
        case .secureFieldBlocked:
            return "Cannot replace inside a password field."
        case .writeFailed:
            return "Could not write the refined text into the target app."
        }
    }
}

enum MacReplacementStrategy {
    /// Verifies the 5-point AX selection fingerprint first, then performs a transient pasteboard
    /// swap + Cmd+V so both TextEdit and Chrome `<textarea>` natively record a single Cmd+Z undo step.
    /// NEVER pastes when the selection cannot be verified.
    case verifiedPasteForUndo

    /// Writes `kAXSelectedTextAttribute` directly (falls back to verifiedPasteForUndo if unsupported).
    case axDirectThenVerifiedPaste
}

final class MacTextReplacer {
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private let strategy: MacReplacementStrategy

    init(strategy: MacReplacementStrategy = .verifiedPasteForUndo) {
        self.strategy = strategy
    }

    /// Atomically verifies that the focused element, range, selected text, and value digest match `expected`,
    /// then replaces ONLY the verified selection in-place.
    func replaceSelection(
        expected: MacSelectionSnapshot,
        with revisedText: String,
        captureLiveSnapshot: () -> MacSelectionSnapshot?
    ) throws {
        if IsSecureEventInputEnabled() {
            throw MacReplaceError.secureFieldBlocked
        }

        // Strict pre-flight verification: NEVER blindly paste if original selection cannot be confirmed.
        guard let live = captureLiveSnapshot(), live.matchesElementAndSelection(expected) else {
            throw MacReplaceError.selectionChanged
        }

        switch strategy {
        case .verifiedPasteForUndo:
            try performVerifiedPasteWithClipboardRestore(revisedText)
        case .axDirectThenVerifiedPaste:
            let status = AXUIElementSetAttributeValue(
                live.element,
                kAXSelectedTextAttribute as CFString,
                revisedText as CFTypeRef
            )
            if status != .success {
                try performVerifiedPasteWithClipboardRestore(revisedText)
            }
        }
    }

    /// In-process helper for NSTextView (also exercised directly by automated Cmd+Z undo E2E tests).
    @MainActor
    static func replaceInTextView(
        _ textView: NSTextView,
        expectedRange: NSRange,
        expectedSelectedText: String,
        with revisedText: String
    ) throws {
        let currentRange = textView.selectedRange()
        guard currentRange == expectedRange,
              let storage = textView.textStorage,
              NSMaxRange(currentRange) <= storage.length else {
            throw MacReplaceError.selectionChanged
        }
        let currentSelected = (storage.string as NSString).substring(with: currentRange)
        guard currentSelected == expectedSelectedText else {
            throw MacReplaceError.selectionChanged
        }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: currentRange, replacementString: revisedText) else {
            throw MacReplaceError.writeFailed
        }
        storage.replaceCharacters(in: currentRange, with: revisedText)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.setSelectedRange(NSRange(location: currentRange.location + (revisedText as NSString).length, length: 0))
    }

    private func performVerifiedPasteWithClipboardRestore(_ text: String) throws {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        let transientItem = NSPasteboardItem()
        transientItem.setString(text, forType: .string)
        transientItem.setData(Data(), forType: Self.transientPasteboardType)
        guard pasteboard.writeObjects([transientItem]) else {
            restorePasteboard(pasteboard, items: savedItems)
            throw MacReplaceError.writeFailed
        }
        let expectedChangeCount = pasteboard.changeCount

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            restorePasteboard(pasteboard, items: savedItems)
            throw MacReplaceError.writeFailed
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)

        // Restore the user's previous clipboard after the target app processes Cmd+V.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180)) {
            if pasteboard.changeCount == expectedChangeCount {
                self.restorePasteboard(pasteboard, items: savedItems)
            }
        }
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            var map: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    map[type] = data
                }
            }
            return map
        }
    }

    private func restorePasteboard(_ pasteboard: NSPasteboard, items: [[NSPasteboard.PasteboardType: Data]]) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { map in
            let item = NSPasteboardItem()
            for (type, data) in map {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
