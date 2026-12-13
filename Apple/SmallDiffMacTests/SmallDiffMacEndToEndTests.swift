import AppKit
import XCTest
import SmallDiffCore
@testable import SmallDiffMac

private struct StaticMockClient: RefineServiceClient {
    let revised: String

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        if revised == selectedText {
            return .looksGood
        }
        return .refined(
            original: selectedText,
            revised: revised,
            segments: WordDiffEngine.diff(original: selectedText, revised: revised)
        )
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(
            endpointDescription: config.displayDestination,
            modelName: config.modelName,
            locality: .loopback,
            detail: "OK"
        )
    }
}

@MainActor
final class SmallDiffMacEndToEndTests: XCTestCase {
    func testTextViewInPlaceReplacementPreservesSurroundingTextAndSupportsCmdZUndo() async throws {
        // Real AppKit NSTextView hosted in an NSWindow so AppKit attaches a live NSUndoManager (same as TextEdit).
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        textView.allowsUndo = true
        window.contentView = textView
        window.makeFirstResponder(textView)

        let initialFullText = "Prefix. I’ll probally miss standup today. Suffix."
        textView.string = initialFullText
        XCTAssertNotNil(textView.undoManager)
        textView.undoManager?.removeAllActions()

        let selectedSubstring = "I’ll probally miss standup today."
        let range = (initialFullText as NSString).range(of: selectedSubstring)
        textView.setSelectedRange(range)

        let client = StaticMockClient(revised: "I’ll probably miss standup today.")
        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: .macOSDefault,
            client: client
        )
        let session = RefineSessionController(client: client, configManager: configManager)

        let anchor = SelectionAnchor(
            sourceID: "TextEdit:plain",
            selectedText: selectedSubstring,
            rangeLocation: range.location,
            rangeLength: range.length,
            contextDigest: SelectionAnchor.localDigest(initialFullText)
        )

        XCTAssertTrue(session.requestRefine(anchor: anchor, isSecureField: false))
        try await waitUntil { !session.state.isLoading }

        // Before user confirms Replace, original text MUST remain completely unchanged.
        XCTAssertEqual(textView.string, initialFullText)
        XCTAssertTrue(session.state.canReplace)

        // Confirm Replace -> ONLY the selected range changes.
        let prep = session.prepareReplacement(currentAnchor: anchor)
        guard case .success(let revisedText) = prep else {
            return XCTFail("Expected replacement text, got \(prep)")
        }
        try MacTextReplacer.replaceInTextView(
            textView,
            expectedRange: range,
            expectedSelectedText: selectedSubstring,
            with: revisedText
        )
        session.didCompleteReplacement()

        XCTAssertEqual(textView.string, "Prefix. I’ll probably miss standup today. Suffix.")
        XCTAssertEqual(session.state, .idle)

        // Native Cmd+Z Undo via NSUndoManager MUST cleanly revert to the original text.
        XCTAssertTrue(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, initialFullText)
    }

    func testTextViewRejectsReplacementIfSelectionChangedBeforeConfirm() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        textView.string = "I’ll probally miss standup today."
        let expectedRange = NSRange(location: 0, length: 33)

        // User moves cursor / clears selection before confirming.
        textView.setSelectedRange(NSRange(location: 5, length: 0))

        XCTAssertThrowsError(
            try MacTextReplacer.replaceInTextView(
                textView,
                expectedRange: expectedRange,
                expectedSelectedText: "I’ll probally miss standup today.",
                with: "I’ll probably miss standup today."
            )
        ) { error in
            XCTAssertEqual(error as? MacReplaceError, .selectionChanged)
        }

        // Original text must remain completely untouched (no blind paste!).
        XCTAssertEqual(textView.string, "I’ll probally miss standup today.")
    }

    func testMenuBarTemplateIconAndStatusItemRegistration() {
        for state in [SmallDiffMenuBarIcon.VisualState.ready, .needsPermission, .paused] {
            let icon = SmallDiffMenuBarIcon.makeImage(state: state)
            XCTAssertTrue(icon.isTemplate)
            XCTAssertEqual(icon.size, NSSize(width: 18, height: 18))
        }

        let controller = StatusBarController(coordinator: SmallDiffMacCoordinator.shared)
        XCTAssertTrue(controller.isStatusItemReady)
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 3.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for async refinement state")
    }
}
