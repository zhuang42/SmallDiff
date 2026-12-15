import AppKit
import SwiftUI
import XCTest
import SmallDiffCore
@testable import SmallDiffMac

@MainActor
final class SmallDiffMacSnapshotTests: XCTestCase {
    private var outputDirectory: URL {
        let envPath = ProcessInfo.processInfo.environment["SMALLDIFF_SNAPSHOT_DIR"]
            ?? "/tmp/smalldiff-snapshots/macOS"
        let url = URL(fileURLWithPath: envPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testCaptureMacCUJSnapshotsAndAssertGeometryConsistency() throws {
        // 1 & 2. Floating Refine Pill (Dark & Light)
        let pill = RefinePillView(onRefine: {})
            .padding(16)
        _ = try renderMacSnapshot(
            pill,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "01_mac_refine_pill_dark.png"
        )
        _ = try renderMacSnapshot(
            pill,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "02_mac_refine_pill_light.png"
        )

        // 3. Preview Popover — Loading State (Dark)
        let loadingAnchor = SelectionAnchor(sourceID: "TextEdit:1", selectedText: "I’ll probally miss standup today.")
        let loadingPopover = PreviewPopoverView(
            state: .loading(anchor: loadingAnchor, requestID: UUID()),
            activeStyle: .minimal,
            modelLabel: "On-Device",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let loadingSize = try renderMacSnapshot(
            loadingPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "03_mac_popover_loading_dark.png"
        )

        // 4 & 5. Preview Popover — Minimal Word Diff (Dark & Light)
        let minimalOrig = "I’ll probally miss standup today, can you explain me why retry_count is 3?"
        let minimalRev = "I’ll probably miss standup today; can you explain why retry_count is 3?"
        let minimalOutcome: RefineOutcome = .refined(
            original: minimalOrig,
            revised: minimalRev,
            segments: WordDiffEngine.diff(original: minimalOrig, revised: minimalRev)
        )
        let minimalAnchor = SelectionAnchor(sourceID: "TextEdit:1", selectedText: minimalOrig)
        let minimalPopover = PreviewPopoverView(
            state: .preview(anchor: minimalAnchor, outcome: minimalOutcome, showDiff: true, isSelectionStale: false),
            activeStyle: .minimal,
            modelLabel: "On-Device",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let minimalDiffSize = try renderMacSnapshot(
            minimalPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "04_mac_popover_minimal_diff_dark.png"
        )
        _ = try renderMacSnapshot(
            minimalPopover,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "05_mac_popover_minimal_diff_light.png"
        )

        // 6 & 7. Preview Popover — Native Rewrite in unified single-well style (Inline Diff Default Dark & Clean Toggle Light)
        let nativeOrig = "Please help me review this PR when you are convenient."
        let nativeRev = "Could you take a look at this PR when you get a chance?"
        let nativeOutcome: RefineOutcome = .refined(
            original: nativeOrig,
            revised: nativeRev,
            segments: WordDiffEngine.diff(original: nativeOrig, revised: nativeRev)
        )
        XCTAssertTrue(nativeOutcome.isFullSentenceRewrite)
        let nativeAnchor = SelectionAnchor(sourceID: "Chrome:textarea", selectedText: nativeOrig)
        let nativeDiffPopover = PreviewPopoverView(
            state: .preview(anchor: nativeAnchor, outcome: nativeOutcome, showDiff: true, isSelectionStale: false),
            activeStyle: .native,
            modelLabel: "gemma4:e4b",
            capturedCurrentSentence: true,
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let nativeCleanPopover = PreviewPopoverView(
            state: .preview(anchor: nativeAnchor, outcome: nativeOutcome, showDiff: false, isSelectionStale: false),
            activeStyle: .native,
            modelLabel: "gemma4:e4b",
            capturedCurrentSentence: true,
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let nativeDiffSize = try renderMacSnapshot(
            nativeDiffPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "06_mac_popover_native_rewrite_dark.png"
        )
        let nativeCleanSize = try renderMacSnapshot(
            nativeCleanPopover,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "07_mac_popover_native_rewrite_light.png"
        )

        // 8 & 9. Preview Popover — Looks Good (Minimal with Try Native [N] bridge & Native)
        let looksGoodMinimalPopover = PreviewPopoverView(
            state: .preview(
                anchor: SelectionAnchor(sourceID: "Notes:1", selectedText: "Please help me review this PR when you are convenient."),
                outcome: .looksGood,
                showDiff: false,
                isSelectionStale: false
            ),
            activeStyle: .minimal,
            modelLabel: "On-Device",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let looksGoodMinimalSize = try renderMacSnapshot(
            looksGoodMinimalPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "08_mac_popover_looks_good_minimal_dark.png"
        )

        let looksGoodNativePopover = PreviewPopoverView(
            state: .preview(
                anchor: SelectionAnchor(sourceID: "Notes:1", selectedText: "I might need another day."),
                outcome: .looksGood,
                showDiff: false,
                isSelectionStale: false
            ),
            activeStyle: .native,
            modelLabel: "On-Device",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let looksGoodNativeSize = try renderMacSnapshot(
            looksGoodNativePopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "09_mac_popover_looks_good_native_dark.png"
        )

        // 10. Preview Popover — Selection Changed Stale Guard + Copy Fallback
        let stalePopover = PreviewPopoverView(
            state: .preview(anchor: minimalAnchor, outcome: minimalOutcome, showDiff: false, isSelectionStale: true),
            activeStyle: .minimal,
            modelLabel: "On-Device",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let staleSize = try renderMacSnapshot(
            stalePopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "10_mac_popover_stale_guard_dark.png"
        )

        // 11. Preview Popover — Error State (Dark)
        let errorPopover = PreviewPopoverView(
            state: .error(anchor: minimalAnchor, error: .timeout, isSelectionStale: false),
            activeStyle: .minimal,
            modelLabel: "gemma4:e4b",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let errorSize = try renderMacSnapshot(
            errorPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "11_mac_popover_error_dark.png"
        )

        // 12. Preview Popover — External Service Consent (Dark)
        let consentPopover = PreviewPopoverView(
            state: .awaitingExternalConsent(
                destination: "https://api.openai.com/v1",
                originKey: "https://api.openai.com",
                anchor: minimalAnchor
            ),
            activeStyle: .minimal,
            modelLabel: "gpt-4o-mini",
            onSwitchStyle: { _ in },
            onToggleDiff: {},
            onReplace: {},
            onCancel: {},
            onRetry: {},
            onApproveConsent: {}
        )
        .padding(8)

        let consentSize = try renderMacSnapshot(
            consentPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "12_mac_popover_consent_dark.png"
        )

        // Hard Geometry Invariants — prevents popover box size jumps between states!
        let allPopoverWidths = [
            loadingSize.width,
            minimalDiffSize.width,
            nativeDiffSize.width,
            nativeCleanSize.width,
            looksGoodMinimalSize.width,
            looksGoodNativeSize.width,
            staleSize.width,
            errorSize.width,
            consentSize.width
        ]
        for width in allPopoverWidths {
            XCTAssertEqual(width, loadingSize.width, accuracy: 1.0, "Every popover state must have identical width")
        }

        XCTAssertEqual(
            loadingSize.height,
            looksGoodMinimalSize.height,
            accuracy: 2.0,
            "Loading and Looks Good (Minimal) popovers must have identical height (got \(loadingSize.height) vs \(looksGoodMinimalSize.height))"
        )
        XCTAssertEqual(
            loadingSize.height,
            looksGoodNativeSize.height,
            accuracy: 2.0,
            "Loading and Looks Good (Native) popovers must have identical height (got \(loadingSize.height) vs \(looksGoodNativeSize.height))"
        )
        XCTAssertEqual(
            loadingSize.height,
            minimalDiffSize.height,
            accuracy: 4.0,
            "Loading and short 2-line Minimal Diff popovers must maintain consistent height (got \(loadingSize.height) vs \(minimalDiffSize.height))"
        )
        XCTAssertEqual(
            loadingSize.height,
            nativeCleanSize.height,
            accuracy: 4.0,
            "Loading and Native Clean popovers must maintain identical height (got \(loadingSize.height) vs \(nativeCleanSize.height))"
        )
        XCTAssertEqual(
            loadingSize.height,
            errorSize.height,
            accuracy: 4.0,
            "Loading and Error popovers must maintain consistent height (got \(loadingSize.height) vs \(errorSize.height))"
        )

        // 13–16. Control Center Window (General Ready + Proactive ON, Permission Needed, Try It Sheet, Refine Settings)
        let coordinator = SmallDiffMacCoordinator()
        defer { coordinator.shutdown() }
        coordinator.shutdown()

        coordinator.trustStatus = .trusted
        coordinator.isEnabled = true
        coordinator.activeConfig.proactiveEnabled = true
        coordinator.selectedMainTab = .general
        _ = try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 540, height: 468),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "13_mac_control_center_status_dark.png"
        )

        coordinator.trustStatus = .untrusted
        coordinator.activeConfig.proactiveEnabled = false
        coordinator.selectedMainTab = .general
        _ = try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 540, height: 468),
            appearanceName: .aqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "14_mac_control_center_permission_light.png"
        )

        coordinator.trustStatus = .trusted
        let wbOrig = "Please help me review this PR when you are convenient."
        let wbRev = "Could you take a look at this PR when you get a chance?"
        let wbOutcome: RefineOutcome = .refined(
            original: wbOrig,
            revised: wbRev,
            segments: WordDiffEngine.diff(original: wbOrig, revised: wbRev)
        )
        _ = try renderMacSnapshot(
            TryItPlaygroundView(
                coordinator: coordinator,
                initialDraft: wbOrig,
                initialStyle: .native,
                initialOutcome: wbOutcome,
                initialLatencyMs: 310
            ),
            size: CGSize(width: 560, height: 520),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "15_mac_workbench_native_dark.png"
        )

        coordinator.trustStatus = .trusted
        coordinator.selectedMainTab = .refine
        _ = try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 540, height: 468),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "16_mac_model_settings_dark.png"
        )

        // 17 & 18. Proactive Suggestion Chip (Dark & Light)
        let proactiveChip = ProactiveChipView(
            previewText: "Could you take a look at this PR when you get a chance?",
            onInspect: {},
            onDismiss: {}
        )
        .padding(16)
        _ = try renderMacSnapshot(
            proactiveChip,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "17_mac_proactive_chip_dark.png"
        )
        _ = try renderMacSnapshot(
            proactiveChip,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "18_mac_proactive_chip_light.png"
        )

        // 19. SayKey Live Voice Dictation HUD (Dark)
        let voiceLiveHUD = VoiceHUDView(
            state: .listening(
                sourceText: nil,
                interimText: "然后合并到 main 分支...",
                finalizedText: "帮我把 SmallDiff 和 QuickNote 的 PR 跑一下测试",
                audioLevel: 0.72,
                elapsedSeconds: 4.2
            ),
            engineBadge: VoiceEngineKind.geminiLive.shortBadge,
            modeLabel: "Smart",
            pushToTalkKeyLabel: "Right ⌥",
            onFinish: {},
            onCancel: {},
            onApproveConsent: {},
            onRetry: {},
            onOpenVoiceSettings: {}
        )
        .padding(8)
        let voiceLiveSize = try renderMacSnapshot(
            voiceLiveHUD,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "19_mac_voice_hud_live_dark.png"
        )
        XCTAssertEqual(
            voiceLiveSize.width,
            loadingSize.width,
            accuracy: 1.0,
            "Voice HUD must match Preview Popover width so Voice Edit -> Word Diff has zero width jump"
        )

        // 20. SayKey Single-Pass Voice Edit HUD (Light)
        let voiceEditHUD = VoiceHUDView(
            state: .listening(
                sourceText: "The meeting is at 2 PM tomorrow.",
                interimText: "把时间改成明天下午三点半，顺便语气客气一点",
                finalizedText: "",
                audioLevel: 0.64,
                elapsedSeconds: 3.0
            ),
            engineBadge: VoiceEngineKind.geminiLive.shortBadge,
            modeLabel: "Smart",
            onFinish: {},
            onCancel: {},
            onApproveConsent: {},
            onRetry: {},
            onOpenVoiceSettings: {}
        )
        .padding(8)
        let voiceEditSize = try renderMacSnapshot(
            voiceEditHUD,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "20_mac_voice_hud_edit_light.png"
        )
        XCTAssertEqual(voiceEditSize.width, loadingSize.width, accuracy: 1.0)

        // 21. Control Center — Distilled SayKey Voice Settings (Dark)
        coordinator.trustStatus = .trusted
        coordinator.voiceConfigManager.recordAdaptiveTerms(
            ["SmallDiff", "SayKey", "SpeechAnalyzer", "蓝舟"],
            source: .userCorrection,
            appBundleID: "com.microsoft.VSCode",
            topicKeys: ["smalldiff"]
        )
        coordinator.selectedMainTab = .voice
        _ = try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 540, height: 468),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "21_mac_control_center_voice_dark.png"
        )
    }

    @discardableResult
    private func renderMacSnapshot<V: View>(
        _ view: V,
        size: CGSize? = nil,
        appearanceName: NSAppearance.Name,
        canvasBackground: NSColor,
        fileName: String
    ) throws -> CGSize {
        guard let appearance = NSAppearance(named: appearanceName) else {
            XCTFail("Missing NSAppearance \(appearanceName.rawValue)")
            return .zero
        }

        let isDark = (appearanceName == .darkAqua)
        let wrapped = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background(Color(nsColor: canvasBackground))

        let hosting = NSHostingView(rootView: wrapped)
        hosting.appearance = appearance
        hosting.layoutSubtreeIfNeeded()

        let resolvedSize = size ?? CGSize(
            width: max(120, ceil(hosting.fittingSize.width)),
            height: max(48, ceil(hosting.fittingSize.height))
        )
        let frame = NSRect(origin: .zero, size: resolvedSize)

        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.isOpaque = true
        window.backgroundColor = canvasBackground
        hosting.frame = frame
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        let pixelWidth = max(1, Int(ceil(resolvedSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(resolvedSize.height * scale)))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            XCTFail("Could not allocate bitmap for \(fileName)")
            return resolvedSize
        }
        rep.size = resolvedSize

        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG for \(fileName)")
            return resolvedSize
        }
        XCTAssertGreaterThan(pngData.count, 2048, "Rendered PNG \(fileName) was unexpectedly empty (\(pngData.count) bytes)")

        let destination = outputDirectory.appendingPathComponent(fileName)
        try pngData.write(to: destination, options: .atomic)

        let attachment = XCTAttachment(data: pngData, uniformTypeIdentifier: "public.png")
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)

        window.orderOut(nil)
        return resolvedSize
    }
}
