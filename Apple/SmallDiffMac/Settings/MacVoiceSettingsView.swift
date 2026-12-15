import SwiftUI
import SmallDiffCore

/// Distilled macOS SayKey Voice settings panel.
/// Shows only the 2 focused engines + 1 API key field (when online) + a collapsed Advanced disclosure
/// containing Adaptive Vocabulary (with inspectable learned-terms sheet) and low-frequency knobs.
struct MacVoiceSettingsView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager
    var onVoiceConfigUpdated: (() -> Void)? = nil

    @State private var engine: VoiceEngineKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var transcriptionMode: VoiceTranscriptionMode
    @State private var simplifiedChinesePreferred: Bool
    @State private var adaptiveVocabularyEnabled: Bool
    @State private var dedicatedAPIKey: String
    @State private var learnedEntries: [AdaptiveVocabEntry]

    @State private var showLearnedSheet = false
    @State private var showAdvanced = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    private static let macPresets: [VoiceServicePreset] = VoiceServicePreset.focusedPresets

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        onVoiceConfigUpdated: (() -> Void)? = nil
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self.onVoiceConfigUpdated = onVoiceConfigUpdated

        let active = voiceConfigManager.activeConfig
        _engine = State(initialValue: active.engine)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _transcriptionMode = State(initialValue: active.transcriptionMode)
        _simplifiedChinesePreferred = State(initialValue: active.simplifiedChinesePreferred)
        _adaptiveVocabularyEnabled = State(initialValue: active.adaptiveVocabularyEnabled)
        _dedicatedAPIKey = State(initialValue: voiceConfigManager.readDedicatedVoiceAPIKey() ?? "")
        _learnedEntries = State(initialValue: voiceConfigManager.adaptiveVocabulary.allEntries())
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    enginePicker
                    credentialSection
                    advancedSection

                    if let statusMessage {
                        statusBanner(message: statusMessage, isError: isError)
                    }
                }
                .padding(SmallDiffTokens.Spacing.pagePadding)
            }

            Divider()

            HStack {
                Spacer()
                Button(action: testAndSave) {
                    if isTesting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Testing…")
                        }
                    } else {
                        Text(engine.requiresNetwork ? "Test & Save" : "Use On-Device")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting)
            }
            .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .onAppear {
            learnedEntries = voiceConfigManager.adaptiveVocabulary.allEntries()
        }
        .sheet(isPresented: $showLearnedSheet) {
            MacLearnedVocabularySheet(
                voiceConfigManager: voiceConfigManager,
                entries: $learnedEntries,
                onUpdated: { onVoiceConfigUpdated?() }
            )
        }
    }

    // MARK: - 2-Engine Picker

    private var enginePicker: some View {
        HStack(spacing: 10) {
            ForEach(Self.macPresets) { preset in
                let isSelected = isPresetSelected(preset)
                Button {
                    applyPreset(preset)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: preset == .geminiLive1 ? "waveform.circle.fill" : "cpu")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset == .geminiLive1 ? "Google Gemini Live 1" : "Apple On-Device")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(preset == .geminiLive1 ? "Real-time ZH+EN · Voice Edit" : "100% Offline · No Key")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.10),
                                lineWidth: isSelected ? 1.5 : 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Credentials / Offline Note

    @ViewBuilder
    private var credentialSection: some View {
        if engine.requiresNetwork {
            VStack(alignment: .leading, spacing: 5) {
                Text(engine.keyLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                SecureField(
                    engine.isGoogleGemini
                        ? "AIza… (shared automatically with Gemini Refine)"
                        : "Paste API Key (stored in Keychain)",
                    text: $dedicatedAPIKey
                )
                .textFieldStyle(.roundedBorder)
            }
            .padding(12)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        } else {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.green)
                Text("100% offline via Apple Dictation / Speech. Audio never leaves your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.green.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.22), lineWidth: 1)
            )
        }
    }

    // MARK: - Progressive Disclosure (Collapsed Advanced)

    private var advancedSection: some View {
        DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Adaptive Vocabulary")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        learnedEntries = voiceConfigManager.adaptiveVocabulary.allEntries()
                        showLearnedSheet = true
                    } label: {
                        HStack(spacing: 3) {
                            Text("Auto · \(learnedEntries.count) learned")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)

                    Toggle("", isOn: $adaptiveVocabularyEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .onChange(of: adaptiveVocabularyEnabled) { _, newValue in
                            voiceConfigManager.setAdaptiveVocabularyEnabled(newValue)
                            onVoiceConfigUpdated?()
                        }
                }

                if engine.supportsSmartMode {
                    HStack {
                        Text("Output Mode")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $transcriptionMode) {
                            ForEach(VoiceTranscriptionMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 152)
                    }
                }

                HStack {
                    Text("Simplified Chinese (简体中文)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("", isOn: $simplifiedChinesePreferred)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }

                if engine.requiresNetwork {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Endpoint URL")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("https://generativelanguage.googleapis.com", text: $baseURLString)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Model")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("gemini-transcribe-live-1", text: $modelName)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 184)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Reset Cloud Consents", role: .destructive) {
                        voiceConfigManager.resetConsents()
                        refineConfigManager.resetConsents()
                        isError = false
                        statusMessage = "Cleared saved cloud approvals."
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.medium))
        .padding(13)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func statusBanner(message: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.green)
                .padding(.top, 1)
            Text(message)
                .font(.callout)
                .foregroundStyle(isError ? Color.red : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (isError ? Color.red : Color.green).opacity(0.08),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
        )
    }

    // MARK: - Helpers & Actions

    private func isPresetSelected(_ preset: VoiceServicePreset) -> Bool {
        switch preset {
        case .geminiLive1: return engine == .geminiLive
        case .geminiTranscribe1: return engine == .geminiTranscribe
        case .openAIGPTTranscribe: return engine == .openAITranscribe
        case .groqWhisper: return engine == .openAICompatibleASR
        case .appleOnDeviceOffline: return engine == .appleOnDevice
        }
    }

    private func applyPreset(_ preset: VoiceServicePreset) {
        let updated = preset.config(preserving: draftConfig)
        engine = updated.engine
        baseURLString = updated.baseURLString
        modelName = updated.modelName
        transcriptionMode = updated.transcriptionMode
        statusMessage = nil
    }

    private var draftConfig: VoiceServiceConfig {
        VoiceServiceConfig(
            engine: engine,
            baseURLString: baseURLString,
            modelName: modelName,
            transcriptionMode: transcriptionMode,
            simplifiedChinesePreferred: simplifiedChinesePreferred,
            reuseRefineAPIKey: true,
            autoShareToKeyboard: true,
            timeoutSeconds: 25,
            lexicon: voiceConfigManager.activeConfig.lexicon,
            triggerMode: voiceConfigManager.activeConfig.triggerMode,
            adaptiveVocabularyEnabled: adaptiveVocabularyEnabled
        )
    }

    private func testAndSave() {
        isTesting = true
        statusMessage = nil
        let draft = draftConfig
        let key = dedicatedAPIKey
        let fallbackKey = refineConfigManager.readAPIKey()

        Task {
            let result = await voiceConfigManager.testAndApply(
                draftConfig: draft,
                draftAPIKey: key,
                fallbackRefineKey: fallbackKey
            )
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let info):
                    isError = false
                    statusMessage = info.detail
                    onVoiceConfigUpdated?()
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active voice engine unchanged."
                }
            }
        }
    }
}

// MARK: - Inspectable Learned Vocabulary Sheet

private struct MacLearnedVocabularySheet: View {
    let voiceConfigManager: VoiceConfigManager
    @Binding var entries: [AdaptiveVocabEntry]
    let onUpdated: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Adaptive Vocabulary")
                        .font(.headline)
                    Text("Learned locally from your active windows and corrections. Ranked per app for Gemini (1,000) & Apple (100).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                if !entries.isEmpty {
                    Button("Clear All", role: .destructive) {
                        voiceConfigManager.clearAdaptiveVocabulary()
                        entries = []
                        onUpdated()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(14)
            .background(.bar)

            Divider()

            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text("No learned terms yet")
                        .font(.subheadline.weight(.medium))
                    Text("SayKey automatically learns names, projects, and technical terms as you dictate or fix transcripts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(entries) { entry in
                            HStack(spacing: 8) {
                                Text(entry.term)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(entry.source == .userCorrection ? "Corrected" : "Context")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(entry.source == .userCorrection ? Color.accentColor : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (entry.source == .userCorrection ? Color.accentColor : Color.secondary).opacity(0.12),
                                        in: Capsule()
                                    )
                                Button {
                                    voiceConfigManager.removeAdaptiveTerm(entry.term)
                                    entries = voiceConfigManager.adaptiveVocabulary.allEntries()
                                    onUpdated()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(entry.term)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Color(nsColor: .controlBackgroundColor),
                                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(width: 460, height: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
