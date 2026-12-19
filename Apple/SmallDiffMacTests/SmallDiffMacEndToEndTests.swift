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

    func testProactiveEndToEndSentenceExtractPromoteReplaceAndCmdZUndoInRealNSTextView() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        textView.allowsUndo = true
        window.contentView = textView
        window.makeFirstResponder(textView)

        let prefix = "Prefix paragraph.\n"
        let targetSentence = "Please help me review this PR when you are convenient."
        let initialFullText = prefix + targetSentence
        textView.string = initialFullText
        textView.undoManager?.removeAllActions()

        // Caret sits at the end of the sentence with length == 0 (NO manual selection!).
        let caretAtEnd = NSRange(location: (initialFullText as NSString).length, length: 0)
        textView.setSelectedRange(caretAtEnd)

        let revisedSentence = "Could you take a look at this PR when you get a chance?"
        let client = StaticMockClient(revised: revisedSentence)
        var config = ServiceConfig.macOSDefault
        config.defaultStyle = .native
        config.proactiveEnabled = true
        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: config,
            client: client
        )
        let proactive = ProactiveSuggestionController(client: client, configManager: configManager)
        let session = RefineSessionController(client: client, configManager: configManager)

        // 1. Read-only extraction & silent background evaluation (MUST NOT alter caret or document!).
        let extracted = try XCTUnwrap(SentenceExtractor.extractSentence(in: textView.string, caretUTF16Offset: caretAtEnd.location))
        XCTAssertEqual(extracted.text, targetSentence)
        let candidateAnchor = SelectionAnchor(
            sourceID: "TextEdit:proactive-appkit",
            selectedText: extracted.text,
            rangeLocation: extracted.locationUTF16,
            rangeLength: extracted.lengthUTF16,
            contextDigest: SelectionAnchor.localDigest(textView.string)
        )

        XCTAssertTrue(proactive.evaluateCandidate(
            anchor: candidateAnchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: ProactiveTimings.sentenceEndDelayMs
        ))
        try await waitUntil { proactive.state.isVisible }

        // Document and caret MUST remain 100% untouched while chip floats!
        XCTAssertEqual(textView.string, initialFullText)
        XCTAssertEqual(textView.selectedRange(), caretAtEnd)

        // 2. User clicks Proactive Chip -> highlight exact sentence & promote to Preview at 0ms.
        let sentenceRange = NSRange(location: extracted.locationUTF16, length: extracted.lengthUTF16)
        textView.setSelectedRange(sentenceRange)
        let ready = try XCTUnwrap(proactive.consumeReadySuggestion())
        XCTAssertTrue(session.presentPrecomputed(
            anchor: candidateAnchor,
            outcome: ready.outcome,
            style: ready.style,
            isSecureField: false
        ))
        XCTAssertTrue(session.state.canReplace)

        // 3. User presses Return (Replace) -> ONLY that sentence updates; surrounding paragraph intact.
        let prep = session.prepareReplacement(currentAnchor: candidateAnchor)
        guard case .success(let replacement) = prep else {
            return XCTFail("Expected replacement, got \(prep)")
        }
        try MacTextReplacer.replaceInTextView(
            textView,
            expectedRange: sentenceRange,
            expectedSelectedText: targetSentence,
            with: replacement
        )
        proactive.rememberAcceptedRevision(
            sourceID: candidateAnchor.sourceID,
            revisedText: replacement,
            style: session.activeStyle
        )
        session.didCompleteReplacement()

        XCTAssertEqual(textView.string, prefix + revisedSentence)
        XCTAssertEqual(session.state, .idle)

        // 4. Native Cmd+Z Undo cleanly restores exact original sentence.
        XCTAssertTrue(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, initialFullText)
    }

    func testAGYAndElectronAppsTriggerWebAccessibilityAndAnchorStaysStable() throws {
        // AGY Desktop & Electron bundle IDs must proactively enable Chromium Accessibility.
        XCTAssertTrue(AXSelectionMonitor.shouldProactivelyEnableWebAccessibility(bundleID: "com.google.antigravity", bundleURL: nil))
        XCTAssertTrue(AXSelectionMonitor.shouldProactivelyEnableWebAccessibility(bundleID: "com.anthropic.claudefordesktop", bundleURL: nil))
        XCTAssertFalse(AXSelectionMonitor.shouldProactivelyEnableWebAccessibility(bundleID: "com.apple.TextEdit", bundleURL: nil))

        // Any app bundle shipping Electron Framework must be auto-detected even with an unknown bundle ID.
        let fakeApp = FileManager.default.temporaryDirectory.appendingPathComponent("FakeElectron-\(UUID().uuidString).app")
        let frameworkDir = fakeApp.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        try FileManager.default.createDirectory(at: frameworkDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: fakeApp) }
        XCTAssertTrue(AXSelectionMonitor.shouldProactivelyEnableWebAccessibility(bundleID: "com.unknown.desktopapp", bundleURL: fakeApp))

        // Transient AXSelectedTextMarkerRange hashes must NOT cause false "Selection changed" staleness.
        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let digest = SelectionAnchor.localDigest("i loves you")
        let snap1 = MacSelectionSnapshot(
            pid: 4242,
            bundleIdentifier: "com.google.antigravity",
            element: appElement,
            selectedRange: nil,
            markerRangeHash: 11111,
            selectedText: "i loves you",
            valueDigest: digest,
            selectionBoundsAppKit: nil
        )
        let snap2 = MacSelectionSnapshot(
            pid: 4242,
            bundleIdentifier: "com.google.antigravity",
            element: appElement,
            selectedRange: nil,
            markerRangeHash: 99999,
            selectedText: "i loves you",
            valueDigest: digest,
            selectionBoundsAppKit: nil
        )
        XCTAssertEqual(snap1.toAnchor(), snap2.toAnchor())
        XCTAssertTrue(snap1.matchesElementAndSelection(snap2))

        // Actual text change must still immediately invalidate the anchor.
        let mutated = MacSelectionSnapshot(
            pid: 4242,
            bundleIdentifier: "com.google.antigravity",
            element: appElement,
            selectedRange: nil,
            markerRangeHash: nil,
            selectedText: "i loves you!",
            valueDigest: SelectionAnchor.localDigest("i loves you!"),
            selectionBoundsAppKit: nil
        )
        XCTAssertNotEqual(snap1.toAnchor(), mutated.toAnchor())
        XCTAssertFalse(snap1.matchesElementAndSelection(mutated))
    }

    func testSinglePassVoiceEditPromotesToWordDiffAndSupportsCmdZUndo() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        textView.allowsUndo = true
        window.contentView = textView
        window.makeFirstResponder(textView)

        let originalFull = "Hi team, the meeting is at 2 PM tomorrow. Thanks!"
        let selected = "the meeting is at 2 PM tomorrow."
        let range = (originalFull as NSString).range(of: selected)
        textView.string = originalFull
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(range)

        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: .googleGeminiDefault,
            client: StaticMockClient(revised: selected)
        )
        let session = RefineSessionController(
            client: StaticMockClient(revised: selected),
            configManager: configManager
        )

        let anchor = SelectionAnchor(
            sourceID: "TextEdit:voice-edit",
            selectedText: selected,
            rangeLocation: range.location,
            rangeLength: range.length,
            contextDigest: SelectionAnchor.localDigest(originalFull)
        )

        // Promote single-pass Gemini Voice Edit output straight into SmallDiff's Word Diff preview!
        let voiceEdited = "the meeting is at 3:30 PM tomorrow."
        let outcome: RefineOutcome = .refined(
            original: selected,
            revised: voiceEdited,
            segments: WordDiffEngine.diff(original: selected, revised: voiceEdited)
        )
        XCTAssertTrue(session.presentPrecomputed(anchor: anchor, outcome: outcome, style: .minimal, isSecureField: false))
        XCTAssertTrue(session.state.canReplace)
        if case .preview(_, _, let showDiff, false) = session.state {
            XCTAssertTrue(showDiff, "INV-01: Voice Edit preview must open with inline word diff enabled by default")
        } else {
            XCTFail("Expected preview state with showDiff == true")
        }

        let prep = session.prepareReplacement(currentAnchor: anchor)
        guard case .success(let replacement) = prep else {
            return XCTFail("Expected replacement, got \(prep)")
        }
        try MacTextReplacer.replaceInTextView(
            textView,
            expectedRange: range,
            expectedSelectedText: selected,
            with: replacement
        )
        session.didCompleteReplacement()

        XCTAssertEqual(textView.string, "Hi team, the meeting is at 3:30 PM tomorrow. Thanks!")
        XCTAssertTrue(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, originalFull)
    }

    func testINV01_DiffAttributedTextRendersStrikethroughAndInsertRuns() {
        let segments = WordDiffEngine.diff(original: "i loves you", revised: "I love you")
        let attributed = DiffAttributedText.render(segments: segments)

        XCTAssertEqual(DiffAttributedText.logicalEditCount(segments: segments), 2)

        var deletedTexts: [String] = []
        var insertedTexts: [String] = []
        for run in attributed.runs {
            let chunk = String(attributed[run.range].characters)
            if run.strikethroughStyle == .single {
                deletedTexts.append(chunk)
            } else if run.backgroundColor != nil {
                insertedTexts.append(chunk)
            }
        }
        XCTAssertEqual(deletedTexts, ["i", "loves"])
        XCTAssertEqual(insertedTexts, ["I", "love"])
    }

    func testVoiceHUDAnchorsAboveFocusedInputBoxAndNeverFollowsMouse() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let hudSize = CGSize(width: 428, height: 184)

        // 1. Bottom chat composer input box (e.g. Antigravity / Slack / Chrome):
        // HUD MUST sit directly ABOVE the input box and horizontally centered over it.
        let composerBox = CGRect(x: 240, y: 54, width: 760, height: 88)
        let composerSession = FloatingPanelGeometry.makeVoiceHUDSession(
            inputBounds: composerBox,
            isWindowFallback: false,
            initialSize: hudSize,
            visibleFrame: visible
        )
        let composerOrigin = FloatingPanelGeometry.origin(for: hudSize, in: composerSession)
        XCTAssertEqual(composerSession.placement, .aboveAnchor)
        XCTAssertGreaterThanOrEqual(composerOrigin.y, composerBox.maxY + FloatingPanelGeometry.anchorGap - 0.5)
        XCTAssertEqual(composerOrigin.x, composerBox.midX - hudSize.width / 2, accuracy: 0.5)

        // Growing live captions (taller HUD) must keep the bottom edge pinned right above the input box (grow upward).
        let tallerHUD = CGSize(width: 428, height: 236)
        let grownOrigin = FloatingPanelGeometry.origin(for: tallerHUD, in: composerSession)
        XCTAssertEqual(grownOrigin.y, composerOrigin.y, accuracy: 0.5)
        XCTAssertEqual(grownOrigin.x, composerOrigin.x, accuracy: 0.5)

        // 2. Right-edge input box must clamp strictly inside visibleFrame with zero right clipping.
        let rightEdgeInput = CGRect(x: 1180, y: 80, width: 240, height: 48)
        let rightSession = FloatingPanelGeometry.makeVoiceHUDSession(
            inputBounds: rightEdgeInput,
            isWindowFallback: false,
            initialSize: hudSize,
            visibleFrame: visible
        )
        let rightOrigin = FloatingPanelGeometry.origin(for: hudSize, in: rightSession)
        XCTAssertLessThanOrEqual(rightOrigin.x + hudSize.width, visible.maxX - FloatingPanelGeometry.screenMargin + 0.5)

        // 3. Caret near very top of screen must automatically flip below the caret.
        let topCaret = CGRect(x: 320, y: 830, width: 2, height: 20)
        let topSession = FloatingPanelGeometry.makeVoiceHUDSession(
            inputBounds: topCaret,
            isWindowFallback: false,
            initialSize: hudSize,
            visibleFrame: visible
        )
        let topOrigin = FloatingPanelGeometry.origin(for: hudSize, in: topSession)
        XCTAssertEqual(topSession.placement, .belowAnchor)
        XCTAssertLessThanOrEqual(topOrigin.y + hudSize.height, topCaret.minY - FloatingPanelGeometry.anchorGap + 0.5)

        // 4. Focused window fallback anchors cleanly at bottom-center of the focused window.
        let focusedWindow = CGRect(x: 100, y: 40, width: 1000, height: 760)
        let winSession = FloatingPanelGeometry.makeVoiceHUDSession(
            inputBounds: focusedWindow,
            isWindowFallback: true,
            initialSize: hudSize,
            visibleFrame: visible
        )
        let winOrigin = FloatingPanelGeometry.origin(for: hudSize, in: winSession)
        XCTAssertEqual(winSession.placement, .aboveAnchor)
        XCTAssertEqual(winOrigin.x, focusedWindow.midX - hudSize.width / 2, accuracy: 0.5)
        XCTAssertGreaterThan(winOrigin.y, focusedWindow.minY)
    }

    func testGlobalHotkeyManagerPushToTalkDispatchAndRightOptionDeviceRelease() async throws {
        // Verify CGEventFlags mapping, including releasing Right Option while Left Option remains held.
        let rightAltOnlyFlags = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x0000_0040)
        XCTAssertEqual(
            GlobalHotkeyManager.mapModifiers(rightAltOnlyFlags, keyCode: PushToTalkStateMachine.rightOptionKeyCode),
            [.option]
        )

        let leftAltRemainingFlags = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x0000_0020)
        XCTAssertEqual(
            GlobalHotkeyManager.mapModifiers(leftAltRemainingFlags, keyCode: PushToTalkStateMachine.rightOptionKeyCode),
            []
        )

        var startCount = 0
        var finishedTooShortFlags: [Bool] = []
        var cancelCount = 0

        let manager = GlobalHotkeyManager(
            armDelaySeconds: 0.03,
            minimumActiveSeconds: 0.04,
            onTrigger: {},
            onVoicePushToTalkStart: { startCount += 1 },
            onVoicePushToTalkFinish: { tooShort in finishedTooShortFlags.append(tooShort) },
            onVoicePushToTalkCancel: { cancelCount += 1 }
        )

        // Left Option must never trigger Push-to-Talk.
        manager.processPushToTalkFlagsChanged(
            keyCode: PushToTalkStateMachine.leftOptionKeyCode,
            modifiers: [.option]
        )
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(startCount, 0)

        // Right Option + letter chord during arming must disarm cleanly.
        manager.processPushToTalkFlagsChanged(
            keyCode: PushToTalkStateMachine.rightOptionKeyCode,
            modifiers: [.option]
        )
        manager.processPushToTalkKeyDown(keyCode: 8) // 'C'
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(startCount, 0)

        // Holding Right Option past arm delay starts dictation; releasing after minimumActiveSeconds finishes cleanly.
        let holdStart = Date()
        manager.processPushToTalkFlagsChanged(
            keyCode: PushToTalkStateMachine.rightOptionKeyCode,
            modifiers: [.option],
            now: holdStart
        )
        try await waitUntil(timeoutSeconds: 1.0) { startCount == 1 }

        try await Task.sleep(nanoseconds: 60_000_000)
        manager.processPushToTalkFlagsChanged(
            keyCode: PushToTalkStateMachine.rightOptionKeyCode,
            modifiers: [],
            now: Date()
        )
        try await waitUntil(timeoutSeconds: 1.0) { finishedTooShortFlags.count == 1 }
        XCTAssertEqual(finishedTooShortFlags, [false])
        XCTAssertEqual(cancelCount, 0)
    }

    func testPushToTalkReleasePreservesConsentAndMissingKeyHUDAndRetriesFromError() async throws {
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let refineClient = StaticMockClient(revised: "Refined.")
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault,
            client: refineClient
        )
        let voiceConfigManager = VoiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault
        )
        let voiceRecorder = MacVoiceRecorder(voiceConfigManager: voiceConfigManager)
        let session = RefineSessionController(client: refineClient, configManager: configManager)
        let monitor = AXSelectionMonitor()
        let panelController = FloatingPanelController(
            session: session,
            monitor: monitor,
            voiceConfigManager: voiceConfigManager,
            voiceRecorder: voiceRecorder
        )
        defer {
            voiceRecorder.cancel()
            panelController.stop()
        }

        // 1. First-time Gemini Live Push-to-Talk without external consent must show consent HUD
        //    AND keep it visible when the user releases Right Option.
        panelController.triggerVoicePushToTalkStart()
        guard case .awaitingExternalConsent(_, let originKey, _) = voiceRecorder.hudState else {
            return XCTFail("Expected awaitingExternalConsent HUD, got \(voiceRecorder.hudState)")
        }

        panelController.triggerVoicePushToTalkFinish(tooShort: true)
        if case .awaitingExternalConsent = voiceRecorder.hudState {
            // Preserved cleanly so user can click Allow & Record.
        } else {
            XCTFail("Releasing Right Option must NOT dismiss the first-time consent HUD; got \(voiceRecorder.hudState)")
        }

        // 2. Once consented, missing API key error HUD must ALSO survive releasing Right Option.
        voiceConfigManager.recordConsent(forOrigin: originKey)
        voiceRecorder.cancel()

        panelController.triggerVoicePushToTalkStart()
        guard case .error(_, let isMissingKey, _) = voiceRecorder.hudState, isMissingKey else {
            return XCTFail("Expected missing-API-key error HUD, got \(voiceRecorder.hudState)")
        }

        panelController.triggerVoicePushToTalkFinish(tooShort: false)
        guard case .error(_, let stillMissingKey, _) = voiceRecorder.hudState, stillMissingKey else {
            return XCTFail("Releasing Right Option must NOT dismiss the missing-API-key error HUD; got \(voiceRecorder.hudState)")
        }

        // 3. Holding Right Option again while an error HUD is displayed must re-run instead of silently no-oping.
        voiceConfigManager.resetConsents()
        panelController.triggerVoicePushToTalkStart()
        if case .awaitingExternalConsent = voiceRecorder.hudState {
            // Successfully dismissed the old error HUD and entered the fresh consent turn.
        } else {
            XCTFail("Expected fresh turn after holding Right Option from error state, got \(voiceRecorder.hudState)")
        }
    }

    func testINV19_LiveAppKitEditableVsReadOnlyControlsAndSelectionOwnership() {
        func snapshot(for view: NSView) -> AXNodeEditabilitySnapshot {
            let role = view.accessibilityRole()?.rawValue ?? ""
            let subrole = view.accessibilitySubrole()?.rawValue
            let isProtected = subrole == NSAccessibility.Subrole.secureTextField.rawValue
            // Mirror real cross-process AXUIElementCopyAttributeValue(node, kAXEnabledAttribute):
            // Only read AXEnabled when the view actually advertises AXEnabled in its accessibility
            // attribute list (NSControl/NSTextField exposes AXEnabled; NSTextView inherits from
            // NSView and returns kAXErrorAttributeUnsupported -> nil over AX IPC, while calling
            // isAccessibilityEnabled() directly in-process returns NSView's unimplemented default false).
            let supportedAttributes = (
                view.perform(NSSelectorFromString("accessibilityAttributeNames"))?
                    .takeUnretainedValue() as? [String]
            ) ?? []
            let isEnabled: Bool? = supportedAttributes.contains(NSAccessibility.Attribute.enabled.rawValue)
                ? view.isAccessibilityEnabled()
                : nil
            return AXNodeEditabilitySnapshot(
                role: role,
                subrole: subrole,
                isEnabled: isEnabled,
                isProtectedContent: isProtected,
                canSetValue: view.isAccessibilitySelectorAllowed(NSSelectorFromString("setAccessibilityValue:")),
                canSetSelectedText: view.isAccessibilitySelectorAllowed(NSSelectorFromString("setAccessibilitySelectedText:")),
                canSetSelectedTextRange: view.isAccessibilitySelectorAllowed(NSSelectorFromString("setAccessibilitySelectedTextRange:")),
                hasEditableAncestor: false,
                isWebElement: false
            )
        }

        // 1. Live editable AppKit NSTextView hosted in a window (TextEdit / Notes / Xcode editor) MUST be accepted.
        let editableWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let editableTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        editableTextView.isEditable = true
        editableTextView.isSelectable = true
        editableTextView.string = "She don't like this."
        editableWindow.contentView = editableTextView
        editableWindow.makeFirstResponder(editableTextView)
        let editableSnapshot = snapshot(for: editableTextView)
        XCTAssertEqual(editableSnapshot.role, NSAccessibility.Role.textArea.rawValue)
        XCTAssertTrue(
            AXEditabilityEvaluator.isDirectlyEditable(editableSnapshot),
            "Live editable NSTextView must be accepted; snapshot=\(editableSnapshot)"
        )

        // 2. Live read-only selectable AppKit NSTextView (Mail reader / Terminal / Console / Preview) MUST be rejected.
        let readOnlyWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let readOnlyTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        readOnlyTextView.isEditable = false
        readOnlyTextView.isSelectable = true
        readOnlyTextView.string = "Read-only document paragraph."
        readOnlyWindow.contentView = readOnlyTextView
        readOnlyWindow.makeFirstResponder(readOnlyTextView)
        let readOnlySnapshot = snapshot(for: readOnlyTextView)
        XCTAssertEqual(readOnlySnapshot.role, NSAccessibility.Role.textArea.rawValue)
        XCTAssertFalse(
            AXEditabilityEvaluator.isDirectlyEditable(readOnlySnapshot),
            "Live read-only selectable NSTextView must NEVER trigger Refine; snapshot=\(readOnlySnapshot)"
        )

        // 3. Live NSSecureTextField MUST be hard-blocked.
        let secureField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        let secureSubrole = secureField.cell?.accessibilitySubrole()?.rawValue
            ?? secureField.accessibilitySubrole()?.rawValue
        let secureSnapshot = AXNodeEditabilitySnapshot(
            role: NSAccessibility.Role.textField.rawValue,
            subrole: secureSubrole ?? NSAccessibility.Subrole.secureTextField.rawValue,
            isEnabled: true,
            isProtectedContent: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(secureSnapshot))
        XCTAssertTrue(AXEditabilityEvaluator.isHardBlocked(secureSnapshot))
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
