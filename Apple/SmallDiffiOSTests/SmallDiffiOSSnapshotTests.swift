import SwiftUI
import UIKit
import XCTest
import SmallDiffCore
@testable import SmallDiffiOS

private struct SnapshotStubClient: RefineServiceClient {
    let outcome: RefineOutcome

    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        outcome
    }

    func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        outcome
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(endpointDescription: "http://192.168.1.10:11434", modelName: config.modelName, locality: .localNetwork, detail: "OK")
    }
}

private struct HangingStubClient: RefineServiceClient {
    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return .looksGood
    }

    func refine(selectedText: String, style: RefineStyle, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return .looksGood
    }

    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(endpointDescription: "http://192.168.1.10:11434", modelName: config.modelName, locality: .localNetwork, detail: "OK")
    }
}

@MainActor
final class SmallDiffiOSSnapshotTests: XCTestCase {
    private var outputDirectory: URL {
        let envPath = ProcessInfo.processInfo.environment["SMALLDIFF_SNAPSHOT_DIR"]
            ?? "/tmp/smalldiff-snapshots/iOS"
        let url = URL(fileURLWithPath: envPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testCaptureiOSCUJSnapshots() async throws {
        let configManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: ServiceConfig(
                provider: .ollama,
                baseURLString: "http://192.168.1.10:11434",
                modelName: "gemma4:e4b",
                defaultStyle: .native
            ),
            client: SnapshotStubClient(outcome: .looksGood)
        )

        // 1 & 2. Companion App — Setup Guide (Light & Dark)
        try renderiOSSnapshot(
            KeyboardSetupGuideView(),
            size: CGSize(width: 393, height: 852),
            style: .light,
            fileName: "01_ios_setup_guide_light.png"
        )
        try renderiOSSnapshot(
            KeyboardSetupGuideView(),
            size: CGSize(width: 393, height: 852),
            style: .dark,
            fileName: "02_ios_setup_guide_dark.png"
        )

        // 3. Companion App — Model Settings with Default Style (Light)
        try renderiOSSnapshot(
            IOSSettingsView(configManager: configManager),
            size: CGSize(width: 393, height: 852),
            style: .light,
            fileName: "03_ios_model_settings_light.png"
        )

        // 4. Custom Keyboard — Offline English QWERTY (Full Access Off, Light)
        let snapshotDraftStore = VoiceDraftStore(directory: nil)
        let offlineProxy = MockKeyboardDocumentProxy(fullText: "Draft message", selectionRange: NSRange(location: 13, length: 0))
        let offlineModel = KeyboardStateModel(
            proxy: offlineProxy,
            configManager: configManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: false,
            needsInputModeSwitchKey: true,
            drafts: snapshotDraftStore
        )
        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: offlineModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .light,
            ignoreSafeArea: true,
            fileName: "04_ios_keyboard_qwerty_light.png"
        )

        // 5. Custom Keyboard — In-Keyboard Minimal Word Diff (Dark)
        let minimalOrig = "I’ll probally miss standup today."
        let minimalRev = "I’ll probably miss standup today."
        let minimalOutcome: RefineOutcome = .refined(
            original: minimalOrig,
            revised: minimalRev,
            segments: WordDiffEngine.diff(original: minimalOrig, revised: minimalRev)
        )
        let minimalConfigManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: ServiceConfig(
                provider: .ollama,
                baseURLString: "http://192.168.1.10:11434",
                modelName: "gemma4:e4b",
                defaultStyle: .minimal
            ),
            client: SnapshotStubClient(outcome: minimalOutcome)
        )
        let minimalProxy = MockKeyboardDocumentProxy(
            fullText: minimalOrig,
            selectionRange: NSRange(location: 0, length: (minimalOrig as NSString).length)
        )
        let minimalModel = KeyboardStateModel(
            proxy: minimalProxy,
            configManager: minimalConfigManager,
            client: SnapshotStubClient(outcome: minimalOutcome),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            drafts: snapshotDraftStore
        )
        minimalModel.tapRefine()
        try await waitUntil(label: "minimal preview") { !minimalModel.sessionState.isLoading }
        minimalModel.toggleDiff()

        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: minimalModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "05_ios_keyboard_minimal_diff_dark.png"
        )

        // 6. Custom Keyboard — In-Keyboard Native Chinglish Smart Stacked Comparison (Dark)
        let nativeOrig = "Please help me review this PR when you are convenient."
        let nativeRev = "Could you take a look at this PR when you get a chance?"
        let nativeOutcome: RefineOutcome = .refined(
            original: nativeOrig,
            revised: nativeRev,
            segments: WordDiffEngine.diff(original: nativeOrig, revised: nativeRev)
        )
        let nativeConfigManager = ServiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: ServiceConfig(
                provider: .ollama,
                baseURLString: "http://192.168.1.10:11434",
                modelName: "gemma4:e4b",
                defaultStyle: .native
            ),
            client: SnapshotStubClient(outcome: nativeOutcome)
        )
        let nativeProxy = MockKeyboardDocumentProxy(
            fullText: nativeOrig,
            selectionRange: NSRange(location: 0, length: (nativeOrig as NSString).length)
        )
        let nativeModel = KeyboardStateModel(
            proxy: nativeProxy,
            configManager: nativeConfigManager,
            client: SnapshotStubClient(outcome: nativeOutcome),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            drafts: snapshotDraftStore
        )
        nativeModel.tapRefine()
        try await waitUntil(label: "native preview") { !nativeModel.sessionState.isLoading }

        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: nativeModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "06_ios_keyboard_native_rewrite_dark.png"
        )

        // 7. Custom Keyboard — Loading State (Dark)
        let loadingProxy = MockKeyboardDocumentProxy(
            fullText: minimalOrig,
            selectionRange: NSRange(location: 0, length: (minimalOrig as NSString).length)
        )
        let loadingModel = KeyboardStateModel(
            proxy: loadingProxy,
            configManager: minimalConfigManager,
            client: HangingStubClient(),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            drafts: snapshotDraftStore
        )
        loadingModel.tapRefine()
        try await waitUntil(label: "loading state") { loadingModel.sessionState.isLoading }

        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: loadingModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "07_ios_keyboard_loading_dark.png"
        )
        loadingModel.cancel()

        // 8. Custom Keyboard — Looks Good + Try Native (Dark)
        let goodProxy = MockKeyboardDocumentProxy(
            fullText: "I might need another day.",
            selectionRange: NSRange(location: 0, length: 25)
        )
        let goodModel = KeyboardStateModel(
            proxy: goodProxy,
            configManager: minimalConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            drafts: snapshotDraftStore
        )
        goodModel.tapRefine()
        try await waitUntil(label: "looks good") { !goodModel.sessionState.isLoading }

        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: goodModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "08_ios_keyboard_looks_good_dark.png"
        )
    }

    private func renderiOSSnapshot<V: View>(
        _ view: V,
        size: CGSize,
        style: UIUserInterfaceStyle,
        ignoreSafeArea: Bool = false,
        fileName: String
    ) throws {
        let wrapped = view.environment(\.colorScheme, style == .dark ? .dark : .light)
        let hosting = UIHostingController(rootView: wrapped)
        hosting.overrideUserInterfaceStyle = style
        if ignoreSafeArea {
            hosting.safeAreaRegions = []
        }

        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.overrideUserInterfaceStyle = style
        window.backgroundColor = .systemBackground

        let containerVC = UIViewController()
        containerVC.overrideUserInterfaceStyle = style
        containerVC.view.backgroundColor = .systemBackground
        containerVC.addChild(hosting)
        containerVC.view.addSubview(hosting.view)
        hosting.didMove(toParent: containerVC)
        hosting.view.frame = CGRect(origin: .zero, size: size)

        window.rootViewController = containerVC
        window.makeKeyAndVisible()

        containerVC.view.layoutIfNeeded()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hosting.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: hosting.view.bounds, format: format)
        let image = renderer.image { _ in
            hosting.view.drawHierarchy(in: hosting.view.bounds, afterScreenUpdates: true)
        }

        guard let pngData = image.pngData() else {
            XCTFail("Failed to encode PNG for \(fileName)")
            return
        }
        XCTAssertGreaterThan(pngData.count, 2048, "iOS snapshot \(fileName) unexpectedly small (\(pngData.count) bytes)")

        let destination = outputDirectory.appendingPathComponent(fileName)
        try pngData.write(to: destination, options: .atomic)

        let attachment = XCTAttachment(data: pngData, uniformTypeIdentifier: "public.png")
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)

        hosting.willMove(toParent: nil)
        hosting.view.removeFromSuperview()
        hosting.removeFromParent()
        window.isHidden = true
    }

    private func waitUntil(
        label: String = "state",
        timeoutSeconds: TimeInterval = 10.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for iOS keyboard snapshot state (\(label))")
    }
}
