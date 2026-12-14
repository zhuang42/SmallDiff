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

    func testPopoverAnchorSessionPreventsCursorDriftAndKeepsHeaderPinnedOnHeightChange() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 860)
        let initialSize = CGSize(width: 416, height: 202)

        // When selectionBounds == nil (e.g. Chrome/Electron webview), anchor captures fallback mouse ONCE.
        let session = FloatingPanelGeometry.makePopoverSession(
            selectionBounds: nil,
            fallbackMouseLocation: CGPoint(x: 420, y: 520),
            initialSize: initialSize,
            visibleFrame: visible
        )
        XCTAssertEqual(session.placement, .belowAnchor)

        let originLoading = FloatingPanelGeometry.origin(for: initialSize, in: session)
        let originLooksGood = FloatingPanelGeometry.origin(for: initialSize, in: session)
        XCTAssertEqual(originLoading, originLooksGood, "Identical state sizes must have zero x/y movement")

        // When height grows (e.g. Native stacked diff expands downward), top edge (header bar) stays pinned!
        let expandedSize = CGSize(width: 416, height: 286)
        let originExpanded = FloatingPanelGeometry.origin(for: expandedSize, in: session)
        XCTAssertEqual(originExpanded.x, originLoading.x, accuracy: 0.01, "Horizontal x must never drift mid-session")
        XCTAssertEqual(
            originExpanded.y + expandedSize.height,
            originLoading.y + initialSize.height,
            accuracy: 0.01,
            "Header top edge (maxY) must stay pinned when placed below anchor"
        )

        // When placed near the bottom edge (aboveAnchor), bottom edge (minY) stays pinned as height grows!
        let bottomSession = FloatingPanelGeometry.makePopoverSession(
            selectionBounds: CGRect(x: 300, y: 90, width: 180, height: 22),
            fallbackMouseLocation: .zero,
            initialSize: initialSize,
            visibleFrame: visible
        )
        XCTAssertEqual(bottomSession.placement, .aboveAnchor)
        let aboveInitial = FloatingPanelGeometry.origin(for: initialSize, in: bottomSession)
        let aboveExpanded = FloatingPanelGeometry.origin(for: expandedSize, in: bottomSession)
        XCTAssertEqual(aboveExpanded.x, aboveInitial.x, accuracy: 0.01)
        XCTAssertEqual(aboveExpanded.y, aboveInitial.y, accuracy: 0.01, "Bottom edge (minY) must stay pinned above selection")
    }

    func testLogicalEditCountPairsSubstitutionsAsSingleEdits() {
        let orig = "I’ll probally miss standup today, can you explain me why retry_count is 3?"
        let rev = "I’ll probably miss standup today; can you explain why retry_count is 3?"
        let segments = WordDiffEngine.diff(original: orig, revised: rev)
        XCTAssertEqual(DiffAttributedText.logicalEditCount(segments: segments), 3)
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
