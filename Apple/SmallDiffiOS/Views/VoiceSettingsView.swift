import SwiftUI
import SmallDiffCore

/// Distilled iOS SayKey Voice settings screen.
/// Uses a single 2-engine segmented picker (`Gemini Live` | `Apple On-Device`), 1 API key field,
/// and a collapsed Advanced disclosure containing Adaptive Vocabulary (with inspectable learned terms).
struct VoiceSettingsView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager

    @State private var engine: VoiceEngineKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var transcriptionMode: VoiceTranscriptionMode
    @State private var simplifiedChinesePreferred: Bool
    @State private var adaptiveVocabularyEnabled: Bool
    @State private var apiKey: String
    @State private var learnedEntries: [AdaptiveVocabEntry]

    @State private var showAdvanced = false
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
        _adaptiveVocabularyEnabled = State(initialValue: active.adaptiveVocabularyEnabled)
        _apiKey = State(initialValue: voiceConfigManager.readDedicatedVoiceAPIKey() ?? "")
        _learnedEntries = State(initialValue: voiceConfigManager.adaptiveVocabulary.allEntries())
    }

    var body: some View {
        Form {
            Section {
                Picker("Engine", selection: Binding(
                    get: { engine == .appleOnDevice ? VoiceEngineKind.appleOnDevice : VoiceEngineKind.geminiLive },
                    set: { next in
                        if next == .geminiLive {
                            applyPreset(.geminiLive1)
                        } else {
                            applyPreset(.appleOnDeviceOffline)
                        }
                    }
                )) {
                    Text("Gemini Live").tag(VoiceEngineKind.geminiLive)
                    Text("Apple On-Device").tag(VoiceEngineKind.appleOnDevice)
                }
                .pickerStyle(.segmented)

                if engine.requiresNetwork {
                    SecureField("Gemini API Key (AIza…)", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text("Voice Engine")
            } footer: {
                if engine.requiresNetwork {
                    Text("Real-time mixed ZH+EN captions and single-pass voice editing. Automatically shares your Gemini key with English Refine.")
                } else {
                    Text("100% offline via Apple Dictation / Speech. Audio never leaves your iPhone.")
                }
            }

            Section {
                Button(action: testAndSave) {
                    HStack {
                        if isTesting {
                            ProgressView()
                                .padding(.trailing, 4)
                            Text("Verifying…")
                        } else {
                            Text(engine.requiresNetwork ? "Test & Save" : "Use On-Device")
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
            }

            Section {
                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    Toggle("Adaptive Vocabulary", isOn: $adaptiveVocabularyEnabled)
                        .onChange(of: adaptiveVocabularyEnabled) { _, newValue in
                            voiceConfigManager.setAdaptiveVocabularyEnabled(newValue)
                        }

                    NavigationLink {
                        IOSLearnedVocabularyView(
                            voiceConfigManager: voiceConfigManager,
                            entries: $learnedEntries
                        )
                    } label: {
                        LabeledContent(
                            "Learned Terms",
                            value: learnedEntries.isEmpty ? "Auto" : "Auto · \(learnedEntries.count)"
                        )
                    }

                    if engine.supportsSmartMode {
                        Picker("Output Mode", selection: $transcriptionMode) {
                            ForEach(VoiceTranscriptionMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Toggle("Simplified Chinese (简体中文)", isOn: $simplifiedChinesePreferred)

                    if engine.requiresNetwork {
                        TextField("Endpoint URL", text: $baseURLString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("Speech Model", text: $modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Button("Reset Cloud Consents", role: .destructive) {
                        voiceConfigManager.resetConsents()
                        refineConfigManager.resetConsents()
                        isError = false
                        statusMessage = "Cleared saved cloud approvals."
                    }
                }
            }
        }
        .navigationTitle("SayKey Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            learnedEntries = voiceConfigManager.adaptiveVocabulary.allEntries()
        }
    }

    private func applyPreset(_ preset: VoiceServicePreset) {
        let updated = preset.config(preserving: draftConfig())
        engine = updated.engine
        baseURLString = updated.baseURLString
        modelName = updated.modelName
        transcriptionMode = updated.transcriptionMode
        statusMessage = nil
    }

    private func draftConfig() -> VoiceServiceConfig {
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
            adaptiveVocabularyEnabled: adaptiveVocabularyEnabled
        )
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

// MARK: - Inspectable Learned Vocabulary Sub-screen

private struct IOSLearnedVocabularyView: View {
    let voiceConfigManager: VoiceConfigManager
    @Binding var entries: [AdaptiveVocabEntry]

    var body: some View {
        List {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Learned Terms Yet",
                    systemImage: "sparkles",
                    description: Text("SayKey automatically learns names, projects, and technical terms locally as you dictate.")
                )
            } else {
                Section {
                    ForEach(entries) { entry in
                        HStack {
                            Text(entry.term)
                                .font(.body)
                            Spacer()
                            Text(entry.source == .userCorrection ? "Corrected" : "Context")
                                .font(.caption)
                                .foregroundStyle(entry.source == .userCorrection ? Color.accentColor : Color.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            voiceConfigManager.removeAdaptiveTerm(entries[index].term)
                        }
                        entries = voiceConfigManager.adaptiveVocabulary.allEntries()
                    }
                } footer: {
                    Text("Stored locally on device. Top relevant terms are automatically sent to Gemini (1,000) or Apple Speech (100).")
                }

                Section {
                    Button("Clear All Learned Terms", role: .destructive) {
                        voiceConfigManager.clearAdaptiveVocabulary()
                        entries = []
                    }
                }
            }
        }
        .navigationTitle("Learned Terms")
        .navigationBarTitleDisplayMode(.inline)
    }
}
