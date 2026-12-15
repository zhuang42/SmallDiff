import SwiftUI
import SmallDiffCore

private enum IOSRefineProviderChoice: String, CaseIterable, Identifiable {
    case gemini
    case openAI
    case macOllama
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openAI: return "OpenAI"
        case .macOllama: return "Mac Ollama"
        case .custom: return "Custom API"
        }
    }

    var providerKind: ProviderKind {
        self == .macOllama ? .ollama : .openAICompatible
    }

    static func infer(from config: ServiceConfig) -> IOSRefineProviderChoice {
        if config.provider == .ollama { return .macOllama }
        let lower = config.baseURLString.lowercased()
        if lower.contains("googleapis.com") { return .gemini }
        if lower.contains("api.openai.com") { return .openAI }
        return .custom
    }
}

/// Distilled iOS Settings screen (3 crisp inset-grouped sections, zero duplicate pickers,
/// zero clipped preset chips, and zero redundant Active Service readouts).
struct IOSSettingsView: View {
    let configManager: ServiceConfigManager
    let voiceConfigManager: VoiceConfigManager

    @State private var choice: IOSRefineProviderChoice
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var defaultStyle: RefineStyle
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
    @State private var showAdvanced = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var activeVoiceConfig: VoiceServiceConfig

    init(
        configManager: ServiceConfigManager,
        voiceConfigManager: VoiceConfigManager = VoiceConfigManager(
            storage: InMemoryConfigStorage(),
            secretStore: InMemorySecretStore()
        )
    ) {
        self.configManager = configManager
        self.voiceConfigManager = voiceConfigManager
        let active = configManager.activeConfig
        _choice = State(initialValue: IOSRefineProviderChoice.infer(from: active))
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _apiKey = State(initialValue: configManager.readAPIKey() ?? "")
        _defaultStyle = State(initialValue: active.defaultStyle)
        _activeVoiceConfig = State(initialValue: voiceConfigManager.activeConfig)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("SayKey Voice") {
                    NavigationLink {
                        VoiceSettingsView(
                            voiceConfigManager: voiceConfigManager,
                            refineConfigManager: configManager
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "waveform.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 26)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Voice & Vocabulary")
                                    .font(.body.weight(.medium))
                                Text(voiceSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    Picker("Default Style", selection: $defaultStyle) {
                        ForEach(RefineStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: defaultStyle) { _, newStyle in
                        configManager.updateDefaultStyle(newStyle)
                    }

                    Picker("Provider", selection: $choice) {
                        ForEach(IOSRefineProviderChoice.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .onChange(of: choice) { _, next in
                        applyChoice(next)
                    }

                    if choice == .macOllama || choice == .custom {
                        TextField(
                            choice == .macOllama ? "http://192.168.1.10:11434" : "Server URL",
                            text: $baseURLString
                        )
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        modelFieldRow
                    }

                    if choice != .macOllama {
                        SecureField(apiKeyPlaceholder, text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if !discoveredModels.isEmpty {
                        Picker("Pick Model", selection: $modelName) {
                            ForEach(discoveredModels) { model in
                                Text(model.displayLabel).tag(model.id)
                            }
                        }
                    }

                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        if choice == .gemini || choice == .openAI {
                            TextField("Server URL", text: $baseURLString)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()

                            modelFieldRow
                        }

                        Button("Reset Cloud Consents", role: .destructive) {
                            configManager.resetConsents()
                            voiceConfigManager.resetConsents()
                            isError = false
                            statusMessage = "Cleared saved cloud approvals."
                        }
                    }
                } header: {
                    Text("English Refine")
                } footer: {
                    if choice == .macOllama {
                        Text("Expose Ollama on your Mac (`OLLAMA_HOST=0.0.0.0:11434`) and enter its LAN IP.")
                    } else if choice == .gemini {
                        Text("One Gemini API key works automatically for both SayKey Voice and English Refine.")
                    }
                }

                Section {
                    Button(action: testAndSave) {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .padding(.trailing, 4)
                                Text("Testing…")
                            } else {
                                Text("Test & Save")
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
            }
            .navigationTitle("Settings")
            .onAppear {
                voiceConfigManager.reloadFromStorage()
                activeVoiceConfig = voiceConfigManager.activeConfig
            }
        }
    }

    private var modelFieldRow: some View {
        HStack {
            TextField("Model", text: $modelName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button(action: fetchModels) {
                if isLoadingModels {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .disabled(isLoadingModels)
            .accessibilityLabel("Fetch Available Models")
        }
    }

    private var voiceSummary: String {
        let count = activeVoiceConfig.lexicon.count
        if count == 0 {
            return activeVoiceConfig.engine.displayName
        }
        return "\(activeVoiceConfig.engine.displayName) · \(count) \(count == 1 ? "term" : "terms")"
    }

    private var apiKeyPlaceholder: String {
        switch choice {
        case .gemini:
            return "Gemini API Key (AIza…)"
        case .openAI:
            return "OpenAI API Key (sk-…)"
        case .custom:
            return "API Key (Keychain)"
        case .macOllama:
            return ""
        }
    }

    private func applyChoice(_ next: IOSRefineProviderChoice) {
        discoveredModels = []
        statusMessage = nil
        switch next {
        case .gemini:
            baseURLString = ServicePreset.googleGemini.config.baseURLString
            modelName = ServicePreset.googleGemini.config.modelName
        case .openAI:
            baseURLString = ServicePreset.openAI.config.baseURLString
            modelName = ServicePreset.openAI.config.modelName
        case .macOllama:
            if !baseURLString.contains(":11434") {
                baseURLString = ServicePreset.lanOllama.config.baseURLString
                modelName = ServicePreset.lanOllama.config.modelName
            }
        case .custom:
            break
        }
    }

    private func fetchModels() {
        isLoadingModels = true
        statusMessage = nil
        let targetProvider = choice.providerKind
        let targetURL = baseURLString
        let draft = ServiceConfig(
            provider: targetProvider,
            baseURLString: targetURL,
            modelName: modelName,
            defaultStyle: defaultStyle
        )
        let key = choice == .macOllama ? "" : apiKey

        Task {
            if let validURL = draft.normalizedBaseURL,
               let probe = await LocalNetworkHelper.probeIfLocalNetwork(url: validURL),
               probe == .permissionDenied {
                await MainActor.run {
                    guard choice.providerKind == targetProvider && baseURLString == targetURL else { return }
                    isLoadingModels = false
                    isError = true
                    statusMessage = "Local Network permission denied. Enable it in iOS Settings → Privacy & Security → Local Network."
                }
                return
            }

            let result = await configManager.fetchAvailableModels(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                guard choice.providerKind == targetProvider && baseURLString == targetURL else { return }
                isLoadingModels = false
                switch result {
                case .success(let models):
                    discoveredModels = models
                    if let first = models.first, !models.contains(where: { $0.id == modelName }) {
                        modelName = first.id
                    }
                    isError = models.isEmpty
                    statusMessage = models.isEmpty
                        ? "Connected, but no models were listed."
                        : "Found \(models.count) available model(s)."
                case .failure(let error):
                    isError = true
                    statusMessage = error.userMessage
                }
            }
        }
    }

    private func testAndSave() {
        isTesting = true
        statusMessage = nil

        let draft = ServiceConfig(
            provider: choice.providerKind,
            baseURLString: baseURLString,
            modelName: modelName,
            defaultStyle: defaultStyle
        )
        let key = choice == .macOllama ? (configManager.readAPIKey() ?? "") : apiKey

        Task {
            if let validURL = draft.normalizedBaseURL,
               let probe = await LocalNetworkHelper.probeIfLocalNetwork(url: validURL) {
                if probe == .permissionDenied {
                    await MainActor.run {
                        isTesting = false
                        isError = true
                        statusMessage = "Local Network permission denied. Enable it in iOS Settings → Privacy & Security → Local Network."
                    }
                    return
                }
            }

            let result = await configManager.testAndApply(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let info):
                    isError = false
                    statusMessage = "\(info.detail) Saved."
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active service unchanged."
                }
            }
        }
    }
}
