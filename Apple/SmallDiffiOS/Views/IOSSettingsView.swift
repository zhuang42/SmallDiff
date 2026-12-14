import SwiftUI
import SmallDiffCore

struct IOSSettingsView: View {
    let configManager: ServiceConfigManager
    let voiceConfigManager: VoiceConfigManager

    @State private var provider: ProviderKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var defaultStyle: RefineStyle
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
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
        let safeProvider = ProviderKind.networkProviders.contains(active.provider) ? active.provider : .openAICompatible
        _provider = State(initialValue: safeProvider)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _apiKey = State(initialValue: configManager.readAPIKey() ?? "")
        _defaultStyle = State(initialValue: active.defaultStyle)
        _activeVoiceConfig = State(initialValue: voiceConfigManager.activeConfig)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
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
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cloud Voice & Lexicon")
                                    .font(.body.weight(.semibold))
                                let cloudCount = activeVoiceConfig.cloudApprovedKeywords().count
                                Text("\(activeVoiceConfig.engine.displayName) · \(cloudCount) \(cloudCount == 1 ? "term" : "terms")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("SayKey Voice Input")
                } footer: {
                    Text("One Google AI Studio API key powers both Google Gemini Live 1 real-time voice and Gemini 3.8 Flash English Refine.")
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
                } header: {
                    Text("English Refine Style")
                } footer: {
                    Text("\(defaultStyle.shortDescription) You can also toggle Minimal / Native directly inside the keyboard preview.")
                }

                Section("Quick Presets") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ServicePreset.iOSPresets) { preset in
                                Button(preset.displayName) {
                                    applyPreset(preset)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("Model Service") {
                    Picker("Provider", selection: $provider) {
                        ForEach(ProviderKind.networkProviders, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: provider) { _, newKind in
                        discoveredModels = []
                        if newKind == .ollama && baseURLString == ServiceConfig.iOSDefault.baseURLString {
                            baseURLString = ServicePreset.lanOllama.config.baseURLString
                            modelName = ServicePreset.lanOllama.config.modelName
                        } else if newKind == .openAICompatible && baseURLString.contains(":11434") {
                            baseURLString = ServiceConfig.iOSDefault.baseURLString
                            modelName = ServiceConfig.iOSDefault.modelName
                        }
                    }

                    TextField("Server URL", text: $baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        TextField("Model Name", text: $modelName)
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

                    if !discoveredModels.isEmpty {
                        Picker("Pick Model", selection: $modelName) {
                            ForEach(discoveredModels) { model in
                                Text(model.displayLabel).tag(model.id)
                            }
                        }
                    }

                    SecureField(
                        baseURLString.lowercased().contains("googleapis.com")
                            ? "Gemini API Key (AIza…, shared with Voice)"
                            : "API Key (Optional, Keychain)",
                        text: $apiKey
                    )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if provider == .ollama {
                    Section("Mac LAN Ollama Setup") {
                        Text("Run Ollama on your Mac bound to your LAN interface (for example `OLLAMA_HOST=0.0.0.0:11434 ollama serve` or enable 'Expose Ollama to the network' in Ollama Settings), then enter `http://<Mac-LAN-IP>:11434`.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Tapping Test & Save (or Fetch Models) runs in the foreground to trigger iOS's Local Network permission prompt so the keyboard extension can reach your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button(action: testAndSave) {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .padding(.trailing, 4)
                                Text("Testing Connection…")
                            } else {
                                Text("Test & Save")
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
                    Text("If connection test fails, your active service is kept unchanged.")
                }

                Section("Active Service") {
                    LabeledContent("Provider", value: configManager.activeConfig.provider.displayName)
                    LabeledContent("Endpoint", value: configManager.activeConfig.displayDestination)
                    LabeledContent("Model", value: configManager.activeConfig.modelName)
                    LabeledContent("Style", value: defaultStyle.displayName)
                }

                Section("Privacy") {
                    Button("Reset External Service Consents", role: .destructive) {
                        configManager.resetConsents()
                        isError = false
                        statusMessage = "External service approvals cleared."
                    }
                }
            }
            .navigationTitle("Models")
            .onAppear {
                voiceConfigManager.reloadFromStorage()
                activeVoiceConfig = voiceConfigManager.activeConfig
            }
        }
    }

    private func applyPreset(_ preset: ServicePreset) {
        let cfg = preset.config
        provider = cfg.provider
        baseURLString = cfg.baseURLString
        modelName = cfg.modelName
        discoveredModels = []
        statusMessage = nil
    }

    private func fetchModels() {
        isLoadingModels = true
        statusMessage = nil
        let targetProvider = provider
        let targetURL = baseURLString
        let draft = ServiceConfig(
            provider: targetProvider,
            baseURLString: targetURL,
            modelName: modelName,
            defaultStyle: defaultStyle
        )
        let key = apiKey
        Task {
            if let validURL = draft.normalizedBaseURL,
               let probe = await LocalNetworkHelper.probeIfLocalNetwork(url: validURL),
               probe == .permissionDenied {
                await MainActor.run {
                    guard provider == targetProvider && baseURLString == targetURL else { return }
                    isLoadingModels = false
                    isError = true
                    statusMessage = "Local Network permission denied. Enable it in iOS Settings → Privacy & Security → Local Network."
                }
                return
            }

            let result = await configManager.fetchAvailableModels(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                guard provider == targetProvider && baseURLString == targetURL else { return }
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
            provider: provider,
            baseURLString: baseURLString,
            modelName: modelName,
            defaultStyle: defaultStyle
        )
        let key = apiKey

        Task {
            if let validURL = draft.normalizedBaseURL,
               let probe = await LocalNetworkHelper.probeIfLocalNetwork(url: validURL) {
                switch probe {
                case .reachable:
                    break
                case .permissionDenied:
                    await MainActor.run {
                        isTesting = false
                        isError = true
                        statusMessage = "Local Network permission denied. Enable it in iOS Settings → Privacy & Security → Local Network. Active service unchanged."
                    }
                    return
                case .unreachable:
                    break
                }
            }

            let result = await configManager.testAndApply(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let info):
                    isError = false
                    statusMessage = "\(info.detail) Service updated."
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active service unchanged."
                }
            }
        }
    }
}
