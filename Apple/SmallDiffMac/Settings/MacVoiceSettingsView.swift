import SwiftUI
import SmallDiffCore

/// macOS SayKey Voice & Personal Lexicon settings panel inside Control Center.
/// Focused 2-engine lineup matching Antigravity Voice Dictation:
/// 1. Google Gemini Transcribe Live 1 (real-time ZH+EN streaming + single-pass voice editing)
/// 2. Apple On-Device (macOS 26+ SpeechAnalyzer / SFSpeechRecognizer — 100% offline, zero API key)
struct MacVoiceSettingsView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager
    var onVoiceConfigUpdated: (() -> Void)? = nil

    @State private var engine: VoiceEngineKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var transcriptionMode: VoiceTranscriptionMode
    @State private var triggerMode: VoiceTriggerMode
    @State private var simplifiedChinesePreferred: Bool
    @State private var reuseRefineAPIKey: Bool
    @State private var dedicatedAPIKey: String
    @State private var lexicon: [VoiceLexiconEntry]
    @State private var newTermInput: String = ""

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
        _triggerMode = State(initialValue: active.triggerMode)
        _simplifiedChinesePreferred = State(initialValue: active.simplifiedChinesePreferred)
        _reuseRefineAPIKey = State(initialValue: active.reuseRefineAPIKey)
        _dedicatedAPIKey = State(initialValue: voiceConfigManager.readDedicatedVoiceAPIKey() ?? "")
        _lexicon = State(initialValue: active.lexicon)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    presetPickerCard
                    connectionCard
                    qualityCard
                    lexiconCard

                    if let statusMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(isError ? Color.red : Color.green)
                                .padding(.top, 1)
                            Text(statusMessage)
                                .font(.callout)
                                .foregroundStyle(isError ? Color.red : Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            (isError ? Color.red : Color.green).opacity(0.08),
                            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                        )
                    }
                }
                .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
                .padding(.vertical, 10)
            }

            Divider()

            HStack {
                Button("Reset Voice Consents") {
                    voiceConfigManager.resetConsents()
                    isError = false
                    statusMessage = "Cleared saved cloud voice upload approvals."
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(action: testAndSave) {
                    if isTesting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Testing…")
                        }
                    } else {
                        Text(engine.requiresNetwork ? "Test & Save" : "Save On-Device")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting)
            }
            .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
            .padding(.vertical, 9)
            .background(.bar)
        }
    }

    // MARK: - Presets (Focused 2-Engine Lineup)

    private var presetPickerCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("SayKey Voice Engine")
                    .font(.headline)
                Spacer()
                Text(triggerMode.shortKeyLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }

            HStack(spacing: 8) {
                ForEach(Self.macPresets) { preset in
                    let isSelected = isPresetSelected(preset)
                    Button {
                        applyPreset(preset)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: preset == .geminiLive1 ? "waveform.circle.fill" : "cpu")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(presetTitle(preset))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(presetSubtitle(preset))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control + 2, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control + 2, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 1.4 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(engine.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Connection & Single API Key

    @ViewBuilder
    private var connectionCard: some View {
        if engine.requiresNetwork {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("API Base URL")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("https://generativelanguage.googleapis.com", text: $baseURLString)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("Speech Model")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("gemini-transcribe-live-1", text: $modelName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 190)
                    }
                }

                VStack(alignment: .leading, spacing: 3.5) {
                    HStack {
                        Text(engine.keyLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("Share with Model Settings", isOn: $reuseRefineAPIKey)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }

                    SecureField(
                        engine.isGoogleGemini
                            ? "Paste Gemini API Key (AIza…) — shared with Gemini 3.8 Flash"
                            : "Paste API Key (stored in Keychain)",
                        text: $dedicatedAPIKey
                    )
                    .textFieldStyle(.roundedBorder)
                }
            }
            .padding(9)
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
                Text("100% offline via Apple SpeechAnalyzer / Speech. Audio never leaves your Mac; no API key required.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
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

    // MARK: - Shortcut, Mode & Language

    private var qualityCard: some View {
        VStack(spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dictation Shortcut")
                        .font(.subheadline.weight(.medium))
                    Text(triggerMode.shortDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Picker("", selection: $triggerMode) {
                    ForEach(VoiceTriggerMode.allCases) { mode in
                        Text(mode.shortKeyLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 194)
            }

            if engine.supportsSmartMode {
                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Transcription Mode")
                            .font(.subheadline.weight(.medium))
                        Text(transcriptionMode.shortDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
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

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Simplified Chinese (简体中文)")
                        .font(.subheadline.weight(.medium))
                    Text(engine.requiresNetwork
                         ? "Preserves intra-sentence ZH+EN mixing, code identifiers, and acronyms."
                         : "Selects Mandarin (zh-CN) when ON or English (en-US) when OFF for Apple Speech.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: $simplifiedChinesePreferred)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
        .padding(9)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Personal Lexicon (Zero-Cost customVocabulary + Automatic Context Grounding)

    private var lexiconCard: some View {
        VStack(alignment: .leading, spacing: 6.5) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Personal Lexicon (Custom Vocabulary)")
                        .font(.subheadline.weight(.semibold))
                    Text("Up to 1,000 terms at zero extra Gemini token cost · auto-enriched from active window identifiers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if lexicon.isEmpty {
                    Button("Add Samples") {
                        voiceConfigManager.installStarterLexiconIfEmpty()
                        lexicon = voiceConfigManager.activeConfig.lexicon
                        onVoiceConfigUpdated?()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                TextField("Add term (e.g. SmallDiff, QuickNote, 蓝舟)…", text: $newTermInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addTerm)
                Button("Add", action: addTerm)
                    .buttonStyle(.bordered)
                    .disabled(newTermInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !lexicon.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], alignment: .leading, spacing: 5) {
                    ForEach(lexicon) { entry in
                        HStack(spacing: 5) {
                            Image(systemName: entry.allowCloud ? "cloud.fill" : "lock.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(entry.allowCloud ? Color.accentColor : Color.secondary)
                            Text(entry.canonical)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                voiceConfigManager.removeLexiconTerm(id: entry.id)
                                lexicon = voiceConfigManager.activeConfig.lexicon
                                onVoiceConfigUpdated?()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
            }
        }
        .padding(9)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Actions

    private func isPresetSelected(_ preset: VoiceServicePreset) -> Bool {
        switch preset {
        case .geminiLive1: return engine == .geminiLive
        case .geminiTranscribe1: return engine == .geminiTranscribe
        case .openAIGPTTranscribe: return engine == .openAITranscribe
        case .groqWhisper: return engine == .openAICompatibleASR
        case .appleOnDeviceOffline: return engine == .appleOnDevice
        }
    }

    private func presetTitle(_ preset: VoiceServicePreset) -> String {
        switch preset {
        case .geminiLive1: return "Google Gemini Live 1"
        case .geminiTranscribe1: return "Gemini 1 Batch"
        case .openAIGPTTranscribe: return "OpenAI GPT"
        case .groqWhisper: return "Groq Whisper"
        case .appleOnDeviceOffline: return "Apple On-Device"
        }
    }

    private func presetSubtitle(_ preset: VoiceServicePreset) -> String {
        switch preset {
        case .geminiLive1: return "Real-time ZH+EN · Voice Edit"
        case .geminiTranscribe1: return "ZDR · Batch"
        case .openAIGPTTranscribe: return "ZH+EN Mix"
        case .groqWhisper: return "Ultra Fast"
        case .appleOnDeviceOffline: return "SpeechAnalyzer · 100% Offline"
        }
    }

    private func applyPreset(_ preset: VoiceServicePreset) {
        let updated = preset.config(preserving: draftConfig)
        engine = updated.engine
        baseURLString = updated.baseURLString
        modelName = updated.modelName
        transcriptionMode = updated.transcriptionMode
        reuseRefineAPIKey = updated.reuseRefineAPIKey
        statusMessage = nil
    }

    private var draftConfig: VoiceServiceConfig {
        VoiceServiceConfig(
            engine: engine,
            baseURLString: baseURLString,
            modelName: modelName,
            transcriptionMode: transcriptionMode,
            simplifiedChinesePreferred: simplifiedChinesePreferred,
            reuseRefineAPIKey: reuseRefineAPIKey,
            autoShareToKeyboard: false,
            timeoutSeconds: 25,
            lexicon: lexicon,
            triggerMode: triggerMode
        )
    }

    private func addTerm() {
        let trimmed = newTermInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        voiceConfigManager.addLexiconTerm(trimmed, allowCloud: true)
        lexicon = voiceConfigManager.activeConfig.lexicon
        newTermInput = ""
        onVoiceConfigUpdated?()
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
                    statusMessage = "\(info.detail) SayKey Voice active."
                    onVoiceConfigUpdated?()
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active voice engine unchanged."
                }
            }
        }
    }
}
