import SwiftUI
import SmallDiffCore

/// Distilled iOS SayKey Voice settings screen.
/// Uses a single 2-engine segmented picker (`Gemini Live` | `Apple On-Device`), 1 API key field,
/// a dedicated Custom Vocabulary sub-screen, and a collapsed Advanced disclosure.
struct VoiceSettingsView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager

    @State private var engine: VoiceEngineKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var transcriptionMode: VoiceTranscriptionMode
    @State private var simplifiedChinesePreferred: Bool
    @State private var apiKey: String
    @State private var lexicon: [VoiceLexiconEntry]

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
        _apiKey = State(initialValue: voiceConfigManager.readDedicatedVoiceAPIKey() ?? "")
        _lexicon = State(initialValue: active.lexicon)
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
                    Text("100% offline via Apple SpeechAnalyzer / Speech. Audio never leaves your iPhone.")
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
                NavigationLink {
                    IOSLexiconView(voiceConfigManager: voiceConfigManager, lexicon: $lexicon)
                } label: {
                    LabeledContent("Custom Vocabulary", value: lexicon.isEmpty ? "None" : "\(lexicon.count)")
                }

                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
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
            lexicon: lexicon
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

// MARK: - Dedicated Custom Vocabulary Sub-screen

private struct IOSLexiconView: View {
    let voiceConfigManager: VoiceConfigManager
    @Binding var lexicon: [VoiceLexiconEntry]
    @State private var newTermCanonical = ""

    var body: some View {
        Form {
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
            } footer: {
                Text("Up to 1,000 terms sent as zero-cost Gemini hints.")
            }

            Section {
                if lexicon.isEmpty {
                    Button {
                        voiceConfigManager.installStarterLexiconIfEmpty()
                        lexicon = voiceConfigManager.activeConfig.lexicon
                    } label: {
                        Label("Add Starter Tech Terms", systemImage: "sparkles")
                    }
                } else {
                    ForEach(lexicon) { entry in
                        HStack {
                            Text(entry.canonical)
                                .font(.body)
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
            }
        }
        .navigationTitle("Custom Vocabulary")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addTerm() {
        let trimmed = newTermCanonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        voiceConfigManager.addLexiconTerm(trimmed, allowCloud: true)
        lexicon = voiceConfigManager.activeConfig.lexicon
        newTermCanonical = ""
    }
}
