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
                provider: .openAICompatible,
                baseURLString: "https://generativelanguage.googleapis.com/v1beta/openai",
                modelName: "gemini-3.8-flash",
                defaultStyle: .native
            ),
            client: SnapshotStubClient(outcome: .looksGood)
        )

        let voiceConfig = VoiceServiceConfig(
            engine: .geminiLive,
            baseURLString: "https://generativelanguage.googleapis.com",
            modelName: "gemini-transcribe-live-1",
            transcriptionMode: .smart,
            simplifiedChinesePreferred: true,
            reuseRefineAPIKey: true,
            autoShareToKeyboard: true
        )
        let voiceConfigManager = VoiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore(),
            defaultConfig: voiceConfig
        )
        let snapshotChannel = SayKeyBridgeChannel(directory: nil, postSignal: { _ in })
        let armedHost = SayKeyDictationHost(
            voiceConfigManager: voiceConfigManager,
            refineConfigManager: configManager,
            channel: snapshotChannel,
            audioHolder: BackgroundAudioHolder(observeSystemNotifications: false),
            enableDarwinObserver: false,
            initialPhase: .ready,
            initialShowReturnBanner: true,
            initialIdleExpiresAt: Date().addingTimeInterval(300)
        )
        let offHost = SayKeyDictationHost(
            voiceConfigManager: voiceConfigManager,
            refineConfigManager: configManager,
            channel: snapshotChannel,
            audioHolder: BackgroundAudioHolder(observeSystemNotifications: false),
            enableDarwinObserver: false,
            initialPhase: .off
        )

        // 1. Companion App — SayKey Armed Keyboard Mic + Return-to-App Banner (Dark)
        try renderiOSSnapshot(
            VoiceDraftView(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: configManager,
                dictationHost: armedHost
            ),
            size: CGSize(width: 393, height: 852),
            style: .dark,
            fileName: "01_ios_saykey_voice_idle_dark.png"
        )

        // 2. Companion App — SayKey Bilingual ZH+EN Scratchpad Ready & Voice Edit Action (Light)
        let bilingualSample = "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge，等我跑完 SmallDiff 的 CI 测试再发版。"
        try renderiOSSnapshot(
            VoiceDraftView(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: configManager,
                dictationHost: offHost,
                initialDraftText: bilingualSample
            ),
            size: CGSize(width: 393, height: 852),
            style: .light,
            fileName: "02_ios_saykey_voice_result_light.png"
        )

        // 3. Companion App — SayKey Voice Settings (Light)
        try renderiOSSnapshot(
            NavigationStack {
                VoiceSettingsView(
                    voiceConfigManager: voiceConfigManager,
                    refineConfigManager: configManager
                )
            },
            size: CGSize(width: 393, height: 852),
            style: .light,
            fileName: "03_ios_voice_settings_light.png"
        )

        // 4. Companion App — Settings Tab (Light)
        try renderiOSSnapshot(
            IOSSettingsView(
                configManager: configManager,
                voiceConfigManager: voiceConfigManager
            ),
            size: CGSize(width: 393, height: 852),
            style: .light,
            fileName: "04_ios_model_settings_light.png"
        )

        let aliveUntil = Date().timeIntervalSince1970 + 60
        let readyHostState = SayKeyHostState(
            phase: .ready,
            aliveUntil: aliveUntil,
            idleExpiresAt: Date().timeIntervalSince1970 + 300,
            commandID: 1,
            audioLevel: 0,
            elapsedSeconds: 0,
            partialText: "",
            resultID: 1,
            resultText: nil,
            resultTimestamp: nil,
            engineBadge: "Gemini Live · 实时",
            isVoiceEdit: false,
            errorMessage: nil,
            needsCloudConsent: false
        )

        // 5. Custom Keyboard — Route A Armed Voice Pad + 1-Tap Undo Pill (Dark)
        let readyProxy = MockKeyboardDocumentProxy(fullText: "发给蓝舟：好的我马上看", selectionRange: NSRange(location: 11, length: 0))
        let readyVoiceModel = KeyboardStateModel(
            proxy: readyProxy,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel,
            initialHostState: readyHostState,
            initialUndoInsertion: KeyboardUndoInsertion(
                insertedCharacterCount: 6,
                replacedOriginalText: nil,
                documentID: readyProxy.documentIdentifier,
                previewText: "好的我马上看"
            )
        )
        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: readyVoiceModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "05_ios_keyboard_voice_pad_dark.png"
        )

        // 6. Custom Keyboard — Route A Unarmed Voice Pad ("Enable SayKey Mic", Light)
        let offProxy = MockKeyboardDocumentProxy(fullText: "发给蓝舟：", selectionRange: NSRange(location: 4, length: 0))
        let offVoiceModel = KeyboardStateModel(
            proxy: offProxy,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel
        )
        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: offVoiceModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .light,
            ignoreSafeArea: true,
            fileName: "06_ios_keyboard_voice_pad_light.png"
        )

        // 7. Custom Keyboard — Route A Live In-Keyboard Recording Waveform + Real-Time Caption (Dark)
        let liveRecordingState = SayKeyHostState(
            phase: .recording,
            aliveUntil: aliveUntil,
            idleExpiresAt: Date().timeIntervalSince1970 + 300,
            commandID: 2,
            audioLevel: 0.78,
            elapsedSeconds: 4,
            partialText: "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge…",
            resultID: 1,
            resultText: nil,
            resultTimestamp: nil,
            engineBadge: "Gemini Live · 实时",
            isVoiceEdit: false,
            errorMessage: nil,
            needsCloudConsent: false
        )
        let liveModel = KeyboardStateModel(
            proxy: offProxy,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel,
            initialHostState: liveRecordingState
        )
        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: liveModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "07_ios_keyboard_voice_live_recording_dark.png"
        )

        // 8. Custom Keyboard — Toggleable Offline English QWERTY (Full Access Off, Light)
        let offlineProxy = MockKeyboardDocumentProxy(fullText: "Draft message", selectionRange: NSRange(location: 13, length: 0))
        let offlineModel = KeyboardStateModel(
            proxy: offlineProxy,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: false,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel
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
            fileName: "08_ios_keyboard_qwerty_fallback_light.png"
        )

        // 9. Custom Keyboard — In-Keyboard Minimal Word Diff (Dark)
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
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: minimalOutcome),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel
        )
        minimalModel.tapRefine()
        try await waitUntil(label: "minimal preview") { !minimalModel.sessionState.isLoading }
        if case .preview(_, _, true, false) = minimalModel.sessionState {
            // INV-01: Inline word diff is already ON by default
        } else {
            XCTFail("INV-01: Expected showDiff == true by default for minimal snapshot")
        }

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
            fileName: "09_ios_keyboard_minimal_diff_dark.png"
        )

        // 10. Custom Keyboard — In-Keyboard Native Rewrite (Dark)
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
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: nativeOutcome),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel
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
            fileName: "10_ios_keyboard_native_rewrite_dark.png"
        )

        // 11. Custom Keyboard — Looks Good + Try Native (Dark)
        let goodProxy = MockKeyboardDocumentProxy(
            fullText: "I might need another day.",
            selectionRange: NSRange(location: 0, length: 25)
        )
        let goodModel = KeyboardStateModel(
            proxy: goodProxy,
            configManager: minimalConfigManager,
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel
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
            fileName: "11_ios_keyboard_looks_good_dark.png"
        )

        // 12. Companion App — Updated Setup Guide for Route A (Dark)
        try renderiOSSnapshot(
            KeyboardSetupGuideView(),
            size: CGSize(width: 393, height: 852),
            style: .dark,
            fileName: "12_ios_setup_guide_dark.png"
        )

        // 13. Companion App — SayKey Real-Time Gemini Live Streaming Captions (Dark)
        try renderiOSSnapshot(
            VoiceDraftView(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: configManager,
                dictationHost: armedHost,
                initialPhase: .recording,
                initialInterimText: "帮我把 SmallDiff 和 QuickNote 的 PR 跑一下测试，然后合并到 main 分支...",
                initialAudioLevel: 0.78,
                initialElapsedSeconds: 5
            ),
            size: CGSize(width: 393, height: 852),
            style: .dark,
            fileName: "13_ios_saykey_live_streaming_dark.png"
        )

        // 14. Custom Keyboard — Route A Field-Changed Non-Blind Recovery Card (INV-03, Dark)
        let recoveryModel = KeyboardStateModel(
            proxy: offProxy,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: SnapshotStubClient(outcome: .looksGood),
            hasFullAccess: true,
            needsInputModeSwitchKey: true,
            channel: snapshotChannel,
            initialHostState: readyHostState,
            initialRecoveryTranscript: KeyboardRecoveryTranscript(
                resultID: 2,
                text: "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。",
                engineBadge: "Gemini Live · 实时"
            )
        )
        try renderiOSSnapshot(
            SmallDiffKeyboardRootView(
                model: recoveryModel,
                onAdvanceNextKeyboard: {},
                nextKeyboardTarget: nil,
                nextKeyboardAction: nil
            )
            .background(Color(uiColor: .secondarySystemBackground)),
            size: CGSize(width: 393, height: 256),
            style: .dark,
            ignoreSafeArea: true,
            fileName: "14_ios_keyboard_voice_recovery_dark.png"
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
