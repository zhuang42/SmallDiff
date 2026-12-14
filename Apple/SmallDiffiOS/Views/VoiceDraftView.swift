import AVFoundation
import SwiftUI
import UIKit
import SmallDiffCore

struct VoiceDraftView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager
    @Binding var autoStartSignal: UUID?

    @StateObject private var recorder: VoiceRecorder
    @Environment(\.scenePhase) private var scene
    @State private var onDeviceLocale = "zh-CN"
    @State private var sharedDraft: VoiceDraft?
    @State private var isShowingVoiceSettings = false
    @State private var isRefiningDraft = false
    @State private var refinedPreviewText: String?
    @State private var activeConfig: VoiceServiceConfig
    @FocusState private var isEditingTranscript: Bool

    private let store: VoiceDraftStore
    private let refineClient: RefineServiceClient

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        autoStartSignal: Binding<UUID?> = .constant(nil),
        store: VoiceDraftStore = .shared,
        refineClient: RefineServiceClient = LLMClient(),
        initialDraftText: String = "",
        initialSharedDraft: VoiceDraft? = nil
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self._autoStartSignal = autoStartSignal
        self.store = store
        self.refineClient = refineClient
        let config = voiceConfigManager.activeConfig
        self._activeConfig = State(initialValue: config)
        self._sharedDraft = State(initialValue: initialSharedDraft)
        self._recorder = StateObject(
            wrappedValue: VoiceRecorder(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: refineConfigManager,
                initialText: initialDraftText,
                initialProviderBadge: initialSharedDraft?.providerLabel ?? (initialDraftText.isEmpty ? nil : config.engine.shortBadge)
            )
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        engineStatusStrip
                        transcriptSurface
                        if let refinedPreviewText {
                            refinedSuggestionCard(refinedPreviewText)
                        }
                        if let message = recorder.message {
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
                    get: { recorder.pendingCloudConsentDestination != nil },
                    set: { if !$0 { recorder.dismissCloudConsent() } }
                ),
                titleVisibility: .visible
            ) {
                Button("Allow & Start Dictating") {
                    recorder.approveCloudConsentAndStart()
                }
                Button("Switch to Apple On-Device") {
                    recorder.dismissCloudConsent()
                    let offline = VoiceServicePreset.appleOnDeviceOffline.config(preserving: activeConfig)
                    try? voiceConfigManager.save(config: offline)
                    activeConfig = offline
                    recorder.start(onDeviceLocale: onDeviceLocale)
                }
                Button("Cancel", role: .cancel) {
                    recorder.dismissCloudConsent()
                }
            } message: {
                Text("Your spoken audio (and cloud-enabled lexicon terms) will be sent to \(recorder.pendingCloudConsentDestination ?? "the configured cloud API") for bilingual transcription. SmallDiff never saves audio to disk.")
            }
            .onAppear {
                activeConfig = voiceConfigManager.activeConfig
                if sharedDraft == nil {
                    sharedDraft = store.pending()
                }
                recorder.onTranscriptReady = { text, badge in
                    if voiceConfigManager.activeConfig.autoShareToKeyboard {
                        publishDraft(text: text, providerLabel: badge)
                    }
                }
                consumeAutoStartIfNeeded()
            }
            .onChange(of: autoStartSignal) { _, _ in
                consumeAutoStartIfNeeded()
            }
            .onDisappear {
                recorder.cancel()
            }
            .task(id: sharedDraft?.id) {
                guard let draft = sharedDraft else { return }
                let remaining = max(0, draft.expires.timeIntervalSinceNow)
                guard remaining > 0 else { return }
                try? await Task.sleep(for: .seconds(remaining))
                if !Task.isCancelled, sharedDraft?.id == draft.id {
                    sharedDraft = store.pending()
                }
            }
            .onChange(of: scene) { _, phase in
                if phase == .active {
                    voiceConfigManager.reloadFromStorage()
                    activeConfig = voiceConfigManager.activeConfig
                    if sharedDraft != nil {
                        sharedDraft = store.pending()
                    }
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
                recorder.cancel("Recording interrupted.", isError: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
                if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    recorder.cancel("Audio device disconnected.", isError: false)
                }
            }
        }
    }

    // MARK: - Subviews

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

                    let cloudTerms = activeConfig.cloudApprovedKeywords().count
                    Text(activeConfig.engine.requiresNetwork
                         ? "中英混杂 · \(cloudTerms) lexicon \(cloudTerms == 1 ? "term" : "terms")"
                         : "Offline Apple Speech · 1 language per turn")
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
                Text("Transcript")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let badge = recorder.lastProviderBadge {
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

            ZStack(alignment: .topLeading) {
                if recorder.text.isEmpty && !isEditingTranscript {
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
                    .frame(minHeight: 148)
                    .focused($isEditingTranscript)
                    .disabled(recorder.phase != .idle)
                    .accessibilityLabel("Voice transcript")
            }

            if let sharedDraft {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Ready in SmallDiff Keyboard")
                            .font(.caption.weight(.semibold))
                        Text("Tap ◀ Back in the top-left to return and tap Insert at Cursor.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Withdraw") {
                        withdrawSharedDraft(sharedDraft)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if !isEmptyText {
                HStack(spacing: 8) {
                    Button {
                        UIPasteboard.general.string = recorder.text
                        recorder.isErrorMessage = false
                        recorder.message = "Copied to clipboard."
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        refineCurrentDraft()
                    } label: {
                        if isRefiningDraft {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                        } else {
                            Label("Refine", systemImage: "wand.and.stars")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRefiningDraft || recorder.phase != .idle)

                    if sharedDraft == nil || sharedDraft?.text != recorder.text {
                        Button {
                            publishDraft(
                                text: recorder.text,
                                providerLabel: recorder.lastProviderBadge ?? activeConfig.engine.shortBadge
                            )
                        } label: {
                            Label("Send", systemImage: "keyboard")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button(role: .destructive) {
                        if let sharedDraft {
                            withdrawSharedDraft(sharedDraft)
                        }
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
                Button("Apply & Share to Keyboard") {
                    recorder.text = revised
                    refinedPreviewText = nil
                    publishDraft(text: revised, providerLabel: "SmallDiff Refined")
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

            // Live audio waveform / elapsed duration
            HStack(spacing: 12) {
                waveformBars
                if recorder.phase == .recording {
                    Text(formatElapsed(recorder.elapsedSeconds))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(recorder.elapsedSeconds >= 50 ? Color.orange : Color.red)
                }
            }
            .frame(height: 26)

            // Primary tactile Voice Orb (76x76 pt ergonomic thumb target)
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
                    // Balanced spacer to keep orb dead-center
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
        let level = CGFloat(recorder.phase == .recording ? max(0.12, recorder.audioLevel) : 0.08)
        let profile: [CGFloat] = [0.35, 0.50, 0.72, 0.58, 0.88, 0.65, 0.96, 1.0, 0.94, 0.68, 0.85, 0.55, 0.74, 0.48, 0.35]

        return HStack(spacing: 4) {
            ForEach(0..<barCount, id: \.self) { index in
                let height = recorder.phase == .recording
                    ? max(4, 24 * level * profile[index])
                    : max(3, 12 * profile[index] * 0.42)
                Capsule()
                    .fill(recorder.phase == .recording ? Color.red : Color.secondary.opacity(0.32))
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
            return activeConfig.engine.requiresNetwork
                ? "Tap to speak · 中英混杂自动识别"
                : "Tap to speak · Apple On-Device"
        case .authorizing:
            return "Checking microphone access…"
        case .recording:
            return recorder.elapsedSeconds >= 50
                ? "Less than 10s left · Tap to finish"
                : "Listening… Tap red button to finish"
        case .transcribing:
            return "Transcribing with \(activeConfig.modelName)…"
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

    private func publishDraft(text: String, providerLabel: String?) {
        isEditingTranscript = false
        do {
            let published = try store.publish(text, providerLabel: providerLabel)
            sharedDraft = published
            VoiceHandoffBridge.notifyDraftReady()
            recorder.isErrorMessage = false
            recorder.message = nil
        } catch {
            recorder.isErrorMessage = true
            recorder.message = "Could not share draft with keyboard. You can still use Copy."
        }
    }

    private func withdrawSharedDraft(_ draft: VoiceDraft) {
        if !store.take(draft), store.pending() == draft {
            recorder.isErrorMessage = true
            recorder.message = "Could not withdraw draft. Try again."
            return
        }
        sharedDraft = nil
    }

    private func refineCurrentDraft() {
        let source = recorder.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        isRefiningDraft = true
        refinedPreviewText = nil
        recorder.message = nil
        let cfg = refineConfigManager.activeConfig
        let key = refineConfigManager.readAPIKey()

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
