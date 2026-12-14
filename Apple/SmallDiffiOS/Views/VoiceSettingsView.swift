import SwiftUI
import SmallDiffCore

struct VoiceSettingsView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager

    @State private var engine: VoiceEngineKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var transcriptionMode: VoiceTranscriptionMode
    @State private var simplifiedChinesePreferred: Bool
    @State private var reuseRefineAPIKey: Bool
    @State private var autoShareToKeyboard: Bool
    @State private var apiKey: String
    @State private var lexicon: [VoiceLexiconEntry]

    @State private var newTermCanonical: String = ""
    @State private var newTermAllowCloud: Bool = true
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    init(voiceConfigManager: VoiceConfigManager, refineConfigManager: ServiceConfigManager) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        let active = voiceConfigManager.activeConfig
        _engine = State(initialValue: active.engine)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _transcriptionMode = State(initialValue: active.transcriptionMode)
        _simplifiedChinesePreferred = State(initialValue: active.simplifiedChinesePreferred)
        _reuseRefineAPIKey = State(initialValue: active.reuseRefineAPIKey)
        _autoShareToKeyboard = State(initialValue: active.autoShareToKeyboard)
        _apiKey = State(initialValue: voiceConfigManager.readDedicatedVoiceAPIKey() ?? "")
        _lexicon = State(initialValue: active.lexicon)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    ForEach(VoiceServicePreset.focusedPresets) { preset in
                        let isSelected = (preset == .geminiLive1 && engine == .geminiLive)
                            || (preset == .appleOnDeviceOffline && engine == .appleOnDevice)
                        Button(presetChipTitle(preset)) {
                            applyPreset(preset)
                        }
                        .buttonStyle(.bordered)
                        .tint(isSelected ? .accentColor : .secondary)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Quick Presets")
            } footer: {
                Text("Google Gemini Live 1 streams real-time mixed ZH+EN captions, up to 1,000 zero-cost custom terms, and single-pass voice editing. Apple On-Device runs 100% offline via SpeechAnalyzer / Speech.")
            }

            Section("Speech Engine") {
                Picker("Engine", selection: $engine) {
                    ForEach(availableEngines) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: engine) { _, newEngine in
                    switch newEngine {
                    case .geminiLive:
                        applyPreset(.geminiLive1)
                    case .geminiTranscribe:
                        applyPreset(.geminiTranscribe1)
                    case .openAITranscribe:
                        applyPreset(.openAIGPTTranscribe)
                    case .openAICompatibleASR:
                        if baseURLString == "apple://on-device" || baseURLString.contains("googleapis.com") {
                            baseURLString = "https://api.groq.com/openai/v1"
                            modelName = "whisper-large-v3-turbo"
                        }
                    case .appleOnDevice:
                        applyPreset(.appleOnDeviceOffline)
                    }
                }

                if engine.requiresNetwork {
                    TextField("Endpoint URL", text: $baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Speech Model", text: $modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Toggle(
                        engine.isGoogleGemini ? "Share Gemini Key with Models" : "Share API Key with Models",
                        isOn: $reuseRefineAPIKey
                    )

                    SecureField(engine.keyLabel, text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section {
                if engine.supportsSmartMode {
                    Picker("Output Mode", selection: $transcriptionMode) {
                        ForEach(VoiceTranscriptionMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Toggle("Simplified Chinese (简体中文)", isOn: $simplifiedChinesePreferred)
                Toggle("Auto-share to Keyboard", isOn: $autoShareToKeyboard)
            } header: {
                Text("Bilingual Behavior")
            } footer: {
                Text(transcriptionMode.shortDescription)
            }

            Section {
                Button(action: testAndSave) {
                    HStack {
                        if isTesting {
                            ProgressView()
                                .padding(.trailing, 4)
                            Text("Verifying Voice API…")
                        } else {
                            Text(engine.requiresNetwork ? "Test & Save Voice Engine" : "Save On-Device Mode")
                                .fontWeight(.semibold)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(isTesting)

                if let statusMessage {
                    Label(statusMessage, systemImage: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(isError ? Color.red : Color.green)
                }
            } footer: {
                Text("API keys are stored exclusively in Apple Keychain. If verification fails, your active engine stays unchanged.")
            }

            Section {
                HStack(spacing: 8) {
                    TextField("Add name, project, or term (e.g. QuickNote)", text: $newTermCanonical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(addTerm)

                    Button("Add", action: addTerm)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newTermCanonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Toggle("Allow sending new term as cloud hint", isOn: $newTermAllowCloud)
                    .font(.footnote)

                if lexicon.isEmpty {
                    Button {
                        voiceConfigManager.installStarterLexiconIfEmpty()
                        lexicon = voiceConfigManager.activeConfig.lexicon
                    } label: {
                        Label("Load Starter Tech Terms (SmallDiff, QuickNote, PR, Xcode)", systemImage: "sparkles")
                            .font(.subheadline)
                    }
                } else {
                    ForEach(lexicon) { entry in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.canonical)
                                    .font(.body.weight(.medium))
                                Text(entry.allowCloud ? "Cloud hint enabled" : "Local only")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                voiceConfigManager.toggleLexiconCloud(id: entry.id)
                                lexicon = voiceConfigManager.activeConfig.lexicon
                            } label: {
                                Image(systemName: entry.allowCloud ? "icloud.fill" : "icloud.slash")
                                    .foregroundStyle(entry.allowCloud ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(entry.allowCloud ? "Disable cloud hint" : "Enable cloud hint")
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            voiceConfigManager.removeLexiconTerm(id: lexicon[index].id)
                        }
                        lexicon = voiceConfigManager.activeConfig.lexicon
                    }
                }
            } header: {
                Text("Personal Lexicon (\(lexicon.count))")
            } footer: {
                Text("Terms with the cloud icon are sent as hints (`custom_vocabulary` / `keywords`) at zero extra Gemini token cost.")
            }

            Section("Voice Privacy") {
                Label("Audio stays in RAM only and is discarded immediately after transcription.", systemImage: "memorychip")
                    .font(.footnote)
                Label("Pure silence and accidental taps are rejected locally before uploading.", systemImage: "mic.slash.fill")
                    .font(.footnote)

                Button("Reset Cloud Voice Consents", role: .destructive) {
                    voiceConfigManager.resetConsents()
                    isError = false
                    statusMessage = "Voice endpoint approvals cleared."
                }
            }
        }
        .navigationTitle("SayKey Voice")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var availableEngines: [VoiceEngineKind] {
        var engines: [VoiceEngineKind] = [.geminiLive, .appleOnDevice]
        if !engines.contains(engine) {
            engines.append(engine)
        }
        return engines
    }

    private func presetChipTitle(_ preset: VoiceServicePreset) -> String {
        switch preset {
        case .geminiLive1: return "Gemini Live 1"
        case .geminiTranscribe1: return "Gemini 1"
        case .openAIGPTTranscribe: return "OpenAI GPT"
        case .groqWhisper: return "Groq"
        case .appleOnDeviceOffline: return "Apple On-Device"
        }
    }

    private func applyPreset(_ preset: VoiceServicePreset) {
        let updated = preset.config(preserving: draftConfig())
        engine = updated.engine
        baseURLString = updated.baseURLString
        modelName = updated.modelName
        transcriptionMode = updated.transcriptionMode
        reuseRefineAPIKey = updated.reuseRefineAPIKey
        statusMessage = nil
    }

    private func draftConfig() -> VoiceServiceConfig {
        VoiceServiceConfig(
            engine: engine,
            baseURLString: baseURLString,
            modelName: modelName,
            transcriptionMode: transcriptionMode,
            simplifiedChinesePreferred: simplifiedChinesePreferred,
            reuseRefineAPIKey: reuseRefineAPIKey,
            autoShareToKeyboard: autoShareToKeyboard,
            timeoutSeconds: 25,
            lexicon: lexicon
        )
    }

    private func addTerm() {
        let trimmed = newTermCanonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        voiceConfigManager.addLexiconTerm(trimmed, allowCloud: newTermAllowCloud)
        lexicon = voiceConfigManager.activeConfig.lexicon
        newTermCanonical = ""
    }

    private func testAndSave() {
        isTesting = true
        statusMessage = nil
        let draft = draftConfig()
        let key = apiKey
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
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active engine unchanged."
                }
            }
        }
    }
}
