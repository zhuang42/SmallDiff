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

    func testCaptureMacCUJSnapshots() throws {
        // 1 & 2. Floating Refine Pill (Dark & Light)
        let pill = RefinePillView(onRefine: {})
            .padding(16)
        try renderMacSnapshot(
            pill,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "01_mac_refine_pill_dark.png"
        )
        try renderMacSnapshot(
            pill,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "02_mac_refine_pill_light.png"
        )

        // 3 & 4. Preview Popover — Minimal Word Diff (Dark & Light)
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

        try renderMacSnapshot(
            minimalPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "03_mac_popover_minimal_diff_dark.png"
        )
        try renderMacSnapshot(
            minimalPopover,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "04_mac_popover_minimal_diff_light.png"
        )

        // 5 & 6. Preview Popover — Native Chinglish Smart Stacked Rewrite + Current Sentence indicator
        let nativeOrig = "Please help me review this PR when you are convenient. This bug has a very big influence on our release time."
        let nativeRev = "Could you take a look at this PR when you get a chance? This bug has a major impact on our release timeline."
        let nativeOutcome: RefineOutcome = .refined(
            original: nativeOrig,
            revised: nativeRev,
            segments: WordDiffEngine.diff(original: nativeOrig, revised: nativeRev)
        )
        XCTAssertTrue(nativeOutcome.isFullSentenceRewrite)
        let nativeAnchor = SelectionAnchor(sourceID: "Chrome:textarea", selectedText: nativeOrig)
        let nativePopover = PreviewPopoverView(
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

        try renderMacSnapshot(
            nativePopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "05_mac_popover_native_rewrite_dark.png"
        )
        try renderMacSnapshot(
            nativePopover,
            appearanceName: .aqua,
            canvasBackground: NSColor(calibratedWhite: 0.94, alpha: 1),
            fileName: "06_mac_popover_native_rewrite_light.png"
        )

        // 7. Preview Popover — Looks Good + Make sound more Native (N) Bridge
        let looksGoodPopover = PreviewPopoverView(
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

        try renderMacSnapshot(
            looksGoodPopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "07_mac_popover_looks_good_bridge_dark.png"
        )

        // 8. Preview Popover — Selection Changed Stale Guard + Copy Fallback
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

        try renderMacSnapshot(
            stalePopover,
            appearanceName: .darkAqua,
            canvasBackground: NSColor(calibratedWhite: 0.14, alpha: 1),
            fileName: "08_mac_popover_stale_guard_dark.png"
        )

        // 9–12. Control Center Window (Status Ready, Permission Needed, Live Workbench, Model Settings)
        let coordinator = SmallDiffMacCoordinator()
        defer { coordinator.shutdown() }

        coordinator.trustStatus = .trusted
        coordinator.isEnabled = true
        coordinator.selectedMainTab = .overview
        try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 580, height: 520),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "09_mac_control_center_status_dark.png"
        )

        coordinator.trustStatus = .untrusted
        coordinator.selectedMainTab = .overview
        try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 580, height: 520),
            appearanceName: .aqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "10_mac_control_center_permission_light.png"
        )

        coordinator.trustStatus = .trusted
        coordinator.selectedMainTab = .playground
        let wbOrig = "Please help me review this PR when you are convenient."
        let wbRev = "Could you take a look at this PR when you get a chance?"
        let wbOutcome: RefineOutcome = .refined(
            original: wbOrig,
            revised: wbRev,
            segments: WordDiffEngine.diff(original: wbOrig, revised: wbRev)
        )
        try renderMacSnapshot(
            TryItPlaygroundView(
                coordinator: coordinator,
                initialDraft: wbOrig,
                initialStyle: .native,
                initialOutcome: wbOutcome,
                initialLatencyMs: 310
            )
            .frame(width: 580, height: 464),
            size: CGSize(width: 580, height: 464),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "11_mac_workbench_native_dark.png"
        )

        coordinator.selectedMainTab = .model
        try renderMacSnapshot(
            SmallDiffMainView(coordinator: coordinator),
            size: CGSize(width: 580, height: 520),
            appearanceName: .darkAqua,
            canvasBackground: .windowBackgroundColor,
            fileName: "12_mac_model_settings_dark.png"
        )
    }

    private func renderMacSnapshot<V: View>(
        _ view: V,
        size: CGSize? = nil,
        appearanceName: NSAppearance.Name,
        canvasBackground: NSColor,
        fileName: String
    ) throws {
        guard let appearance = NSAppearance(named: appearanceName) else {
            XCTFail("Missing NSAppearance \(appearanceName.rawValue)")
            return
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
            return
        }
        rep.size = resolvedSize

        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG for \(fileName)")
            return
        }
        XCTAssertGreaterThan(pngData.count, 2048, "Rendered PNG \(fileName) was unexpectedly empty (\(pngData.count) bytes)")

        let destination = outputDirectory.appendingPathComponent(fileName)
        try pngData.write(to: destination, options: .atomic)

        let attachment = XCTAttachment(data: pngData, uniformTypeIdentifier: "public.png")
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)

        window.orderOut(nil)
    }
}
