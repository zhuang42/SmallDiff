import AVFoundation
import SwiftUI
import UIKit
import SmallDiffCore

struct VoiceDraftView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager
    @ObservedObject var dictationHost: SayKeyDictationHost
    @Binding var autoStartSignal: UUID?

    @StateObject private var recorder: VoiceRecorder
    @Environment(\.scenePhase) private var scene
    @State private var onDeviceLocale = "zh-CN"
    @State private var isShowingVoiceSettings = false
    @State private var isRefiningDraft = false
    @State private var refinedPreviewText: String?
    @State private var activeConfig: VoiceServiceConfig
    @FocusState private var isEditingTranscript: Bool

    private let refineClient: RefineServiceClient

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        dictationHost: SayKeyDictationHost,
        autoStartSignal: Binding<UUID?> = .constant(nil),
        refineClient: RefineServiceClient = LLMClient(),
        initialDraftText: String = "",
        initialPhase: VoiceRecorder.Phase = .idle,
        initialInterimText: String = "",
        initialIsVoiceEditing: Bool = false,
        initialAudioLevel: Float = 0,
        initialElapsedSeconds: Int = 0
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self.dictationHost = dictationHost
        self._autoStartSignal = autoStartSignal
        self.refineClient = refineClient
        let config = voiceConfigManager.activeConfig
        self._activeConfig = State(initialValue: config)
        self._recorder = StateObject(
            wrappedValue: VoiceRecorder(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: refineConfigManager,
                audioHolder: dictationHost.audioHolder,
                isBackgroundHostHolding: { [weak dictationHost] in
                    dictationHost?.isSessionActive ?? false
                },
                isBackgroundHostBusy: { [weak dictationHost] in
                    dictationHost?.isActivelyRecordingOrProcessing ?? false
                },
                initialText: initialDraftText,
                initialProviderBadge: initialDraftText.isEmpty ? nil : config.engine.shortBadge,
                initialPhase: initialPhase,
                initialInterimText: initialInterimText,
                initialIsVoiceEditing: initialIsVoiceEditing,
                initialAudioLevel: initialAudioLevel,
                initialElapsedSeconds: initialElapsedSeconds
            )
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        keyboardMicSessionCard
                        engineStatusStrip
                        transcriptSurface
                        if let refinedPreviewText {
                            refinedSuggestionCard(refinedPreviewText)
                        }
                        if let message = recorder.message ?? dictationHost.statusMessage {
                            statusNotice(message, isError: recorder.isErrorMessage)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
                .scrollDismissesKeyboard(.interactively)

                Divider()
                voiceCaptureDock
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("SayKey")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingVoiceSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Voice Engine & Lexicon Settings")
                }
            }
            .sheet(isPresented: $isShowingVoiceSettings, onDismiss: {
                voiceConfigManager.reloadFromStorage()
                activeConfig = voiceConfigManager.activeConfig
                dictationHost.renewIdleTimerIfActive()
            }) {
                NavigationStack {
                    VoiceSettingsView(
                        voiceConfigManager: voiceConfigManager,
                        refineConfigManager: refineConfigManager
                    )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isShowingVoiceSettings = false }
                        }
                    }
                }
            }
            .confirmationDialog(
                "Send Audio to Cloud Speech API?",
                isPresented: Binding(
                    get: {
                        recorder.pendingCloudConsentDestination != nil
                            || dictationHost.pendingCloudConsentDestination != nil
                    },
                    set: { isPresented in
                        if !isPresented {
                            recorder.dismissCloudConsent()
                            dictationHost.dismissCloudConsent()
                        }
                    }
                ),
                titleVisibility: .visible
            ) {
                Button("Allow & Start Dictating") {
                    if dictationHost.pendingCloudConsentDestination != nil {
                        Task { await dictationHost.approveCloudConsent() }
                    } else {
                        recorder.approveCloudConsentAndStart()
                    }
                }
                Button("Switch to Apple On-Device") {
                    if dictationHost.pendingCloudConsentDestination != nil {
                        Task {
                            await dictationHost.switchToAppleOnDeviceAndArm()
                            activeConfig = voiceConfigManager.activeConfig
                        }
                    } else {
                        recorder.dismissCloudConsent()
                        let offline = VoiceEngineKind.appleOnDevice.defaultConfig(preserving: activeConfig)
                        try? voiceConfigManager.save(config: offline)
                        activeConfig = offline
                        recorder.start(onDeviceLocale: onDeviceLocale)
                    }
                }
                Button("Cancel", role: .cancel) {
                    recorder.dismissCloudConsent()
                    dictationHost.dismissCloudConsent()
                }
            } message: {
                let destination = dictationHost.pendingCloudConsentDestination
                    ?? recorder.pendingCloudConsentDestination
                    ?? "the configured cloud API"
                Text("Your spoken audio (and local adaptive vocabulary hints) will be sent to \(destination) for real-time bilingual transcription. SmallDiff never saves audio to disk.")
            }
            .onAppear {
                activeConfig = voiceConfigManager.activeConfig
                consumeAutoStartIfNeeded()
            }
            .onChange(of: autoStartSignal) { _, _ in
                consumeAutoStartIfNeeded()
            }
            .onDisappear {
                recorder.cancel()
            }
            .onChange(of: scene) { _, phase in
                if phase == .active {
                    voiceConfigManager.reloadFromStorage()
                    activeConfig = voiceConfigManager.activeConfig
                    consumeAutoStartIfNeeded()
                } else if phase == .background {
                    if recorder.phase == .recording {
                        recorder.stop()
                    } else if recorder.phase == .authorizing {
                        recorder.cancel()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
                if recorder.phase == .recording || recorder.phase == .authorizing {
                    recorder.cancel("Recording interrupted.", isError: false)
                }
            }
        }
    }

    // MARK: - Subviews

    private var keyboardMicSessionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dictationHost.isSessionActive ? Color.green : Color(uiColor: .tertiaryLabel))
                    .frame(width: 9, height: 9)

                VStack(alignment: .leading, spacing: 2) {
                    Text(dictationHost.isSessionActive ? "Keyboard Voice Armed" : "In-Keyboard Voice Off")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(keyboardSessionSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if dictationHost.isSessionActive {
                    Button("Stop") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await dictationHost.end(reason: nil) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                } else {
                    Button("Arm Mic") {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await dictationHost.activate(fromKeyboardLaunch: false) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if dictationHost.showReturnToAppBanner && dictationHost.isSessionActive {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(.green)
                    Text("Tap ◀ in the top-left to return to your app and dictate directly in the keyboard.")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    dictationHost.isSessionActive ? Color.green.opacity(0.28) : Color.clear,
                    lineWidth: 1
                )
        )
    }

    private var keyboardSessionSubtitle: String {
        switch dictationHost.phase {
        case .off:
            return "Arm once for 5 min of instant in-keyboard dictation."
        case .recording:
            return "Listening in keyboard…"
        case .processing:
            return "Finalizing keyboard transcript…"
        case .ready, .done, .failed:
            return "Speak in any app without switching · Auto-off after 5 min idle"
        }
    }

    private var engineStatusStrip: some View {
        Button {
            isShowingVoiceSettings = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: activeConfig.engine.requiresNetwork ? "waveform.circle.fill" : "iphone")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(activeConfig.engine.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if activeConfig.engine.requiresNetwork {
                            Text(activeConfig.transcriptionMode.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    let capability = activeConfig.engine.supportsLiveStreaming ? "实时流式 · 中英混杂" : "中英混杂"
                    let vocabTag = activeConfig.adaptiveVocabularyEnabled ? " · Auto vocab" : ""
                    Text(activeConfig.engine.requiresNetwork
                         ? "\(capability)\(vocabTag)"
                         : "Offline Apple SpeechAnalyzer\(vocabTag)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private var transcriptSurface: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Scratchpad")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if recorder.phase == .recording {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 7, height: 7)
                        Text(recorder.isVoiceEditingDraft ? "LIVE VOICE EDIT" : "LIVE STREAM")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.red)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.12), in: Capsule())
                } else if let badge = recorder.lastProviderBadge {
                    HStack(spacing: 4) {
                        Text(badge)
                        if let latency = recorder.lastLatencyMs, latency > 0 {
                            Text("· \(latency) ms")
                        }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }

            if recorder.phase == .recording && recorder.isVoiceEditingDraft {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Spoken edit command:")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(recorder.liveInterimText.isEmpty
                         ? "Speak your edit (e.g. “语气客气一点” or “把时间改成周三”)…"
                         : recorder.liveInterimText)
                        .font(.callout)
                        .foregroundStyle(recorder.liveInterimText.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(
                    Color.accentColor.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }

            if recorder.phase == .recording && !recorder.isVoiceEditingDraft && recorder.text.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if !recorder.liveInterimText.isEmpty {
                        Text(recorder.liveInterimText)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("Listening… speak Chinese, English, or mixed ZH+EN naturally.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 6) {
                        Image(systemName: "waveform")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("Real-time captions via \(activeConfig.modelName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
            } else {
                if recorder.phase == .recording && !recorder.isVoiceEditingDraft && !recorder.liveInterimText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Live caption:")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(recorder.liveInterimText)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(10)
                    .background(
                        Color.accentColor.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }

                ZStack(alignment: .topLeading) {
                    if recorder.text.isEmpty && !isEditingTranscript && recorder.phase == .idle {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Speak naturally in Chinese, English, or both mixed together.")
                                .font(.body)
                                .foregroundStyle(.secondary)
                            Text("Example: “跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。”")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                    }

                    TextEditor(text: $recorder.text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 126)
                        .focused($isEditingTranscript)
                        .disabled(recorder.phase != .idle)
                        .accessibilityLabel("Voice transcript")
                }
            }

            if !isEmptyText {
                HStack(spacing: 6) {
                    if activeConfig.engine.supportsVoiceEditing {
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            isEditingTranscript = false
                            recorder.start(onDeviceLocale: onDeviceLocale, editingDraft: true)
                        } label: {
                            Label("Voice Edit", systemImage: "mic.fill")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(recorder.phase != .idle)
                    }

                    Button {
                        refineCurrentDraft()
                    } label: {
                        if isRefiningDraft {
                            ProgressView()
                        } else {
                            Label("Refine", systemImage: "wand.and.stars")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(isRefiningDraft || recorder.phase != .idle)

                    Button {
                        UIPasteboard.general.string = recorder.text
                        recorder.isErrorMessage = false
                        recorder.message = "Copied to clipboard."
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 2)

                    Button(role: .destructive) {
                        recorder.text = ""
                        refinedPreviewText = nil
                        recorder.message = nil
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Clear transcript")
                }
                .disabled(recorder.phase != .idle)
            }
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private func refinedSuggestionCard(_ revised: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Polished English", systemImage: "wand.and.stars")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Button("Dismiss") { refinedPreviewText = nil }
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(verbatim: revised)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Spacer()
                Button("Apply") {
                    recorder.text = revised
                    refinedPreviewText = nil
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
    }

    private func statusNotice(_ text: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.accentColor)
                .padding(.top, 1)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            (isError ? Color.orange : Color.accentColor).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private var voiceCaptureDock: some View {
        VStack(spacing: 12) {
            if !activeConfig.engine.requiresNetwork && recorder.phase == .idle {
                Picker("Offline Language", selection: $onDeviceLocale) {
                    Text("普通话").tag("zh-CN")
                    Text("English").tag("en-US")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }

            HStack(spacing: 12) {
                waveformBars
                if recorder.phase == .recording {
                    Text(formatElapsed(recorder.elapsedSeconds))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(recorder.elapsedSeconds >= 50 ? Color.orange : Color.red)
                }
            }
            .frame(height: 26)

            HStack(spacing: 28) {
                if recorder.phase == .recording || recorder.phase == .transcribing {
                    Button {
                        recorder.cancel()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 48, height: 48)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel dictation")
                }

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    isEditingTranscript = false
                    switch recorder.phase {
                    case .idle:
                        recorder.start(onDeviceLocale: onDeviceLocale)
                    case .recording:
                        recorder.stop()
                    case .authorizing, .transcribing:
                        break
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(orbFillColor)
                            .frame(width: 76, height: 76)
                            .shadow(color: orbFillColor.opacity(0.28), radius: 10, x: 0, y: 4)

                        switch recorder.phase {
                        case .idle:
                            Image(systemName: "mic.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                        case .recording:
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.white)
                                .frame(width: 24, height: 24)
                        case .authorizing, .transcribing:
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(recorder.phase == .authorizing || recorder.phase == .transcribing)
                .accessibilityLabel(recorder.phase == .recording ? "Stop speaking" : "Tap to speak")

                if recorder.phase == .recording || recorder.phase == .transcribing {
                    Color.clear.frame(width: 48, height: 48)
                }
            }

            Text(dockCaption)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var waveformBars: some View {
        let barCount = 15
        let level = CGFloat(recorder.phase == .recording ? max(0.14, recorder.audioLevel) : 1.0)
        let profile: [CGFloat] = [0.22, 0.36, 0.54, 0.42, 0.78, 0.58, 0.92, 1.0, 0.90, 0.60, 0.76, 0.44, 0.56, 0.34, 0.22]

        return HStack(spacing: 4) {
            ForEach(0..<barCount, id: \.self) { index in
                let height = recorder.phase == .recording
                    ? max(4, 24 * level * profile[index])
                    : max(4, 15 * profile[index])
                Capsule()
                    .fill(recorder.phase == .recording ? Color.red : Color.accentColor.opacity(0.32))
                    .frame(width: 3, height: height)
                    .animation(.easeOut(duration: 0.09), value: recorder.audioLevel)
            }
        }
    }

    private var orbFillColor: Color {
        switch recorder.phase {
        case .idle:
            return Color.accentColor
        case .recording:
            return Color.red
        case .authorizing, .transcribing:
            return Color.accentColor.opacity(0.85)
        }
    }

    private var dockCaption: String {
        switch recorder.phase {
        case .idle:
            if activeConfig.engine.supportsLiveStreaming {
                return "Tap to speak · Gemini Live 实时中英混杂"
            }
            return activeConfig.engine.requiresNetwork
                ? "Tap to speak · 中英混杂自动识别"
                : "Tap to speak · Apple On-Device"
        case .authorizing:
            return "Checking microphone access…"
        case .recording:
            if recorder.elapsedSeconds >= 50 {
                return "Less than 10s left · Tap to finish"
            }
            return recorder.isVoiceEditingDraft
                ? "Voice editing draft… Tap red button to apply"
                : "Live streaming… Tap red button to finish"
        case .transcribing:
            return recorder.isVoiceEditingDraft
                ? "Applying single-pass voice edit…"
                : "Finalizing with \(activeConfig.modelName)…"
        }
    }

    private var isEmptyText: Bool {
        recorder.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func formatElapsed(_ seconds: Int) -> String {
        String(format: "%d:%02d / 1:00", seconds / 60, seconds % 60)
    }

    private func consumeAutoStartIfNeeded() {
        guard autoStartSignal != nil else { return }
        autoStartSignal = nil
        if recorder.phase == .idle {
            isEditingTranscript = false
            recorder.start(onDeviceLocale: onDeviceLocale)
        }
    }

    private func refineCurrentDraft() {
        let source = recorder.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        isRefiningDraft = true
        refinedPreviewText = nil
        recorder.message = nil
        let cfg = refineConfigManager.activeConfig
        let key = refineConfigManager.effectiveAPIKey(for: cfg)

        Task {
            do {
                let outcome = try await refineClient.refine(
                    selectedText: source,
                    style: cfg.defaultStyle,
                    config: cfg,
                    apiKey: key
                )
                await MainActor.run {
                    isRefiningDraft = false
                    switch outcome {
                    case .looksGood:
                        recorder.isErrorMessage = false
                        recorder.message = "English already looks natural — no edits needed."
                    case .refined(_, let revised, _):
                        refinedPreviewText = revised
                    }
                }
            } catch let refineError as RefineError {
                await MainActor.run {
                    isRefiningDraft = false
                    recorder.isErrorMessage = true
                    recorder.message = refineError.userMessage
                }
            } catch {
                await MainActor.run {
                    isRefiningDraft = false
                    recorder.isErrorMessage = true
                    recorder.message = error.localizedDescription
                }
            }
        }
    }
}
