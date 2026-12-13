import SwiftUI
import SmallDiffCore

struct MacSettingsView: View {
    let configManager: ServiceConfigManager

    @State private var provider: ProviderKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    private var availableProviders: [ProviderKind] {
        MacHybridRefineClient.isAppleOnDeviceSupportedOnCurrentOS
            ? ProviderKind.allCases
            : ProviderKind.networkProviders
    }

    private var availablePresets: [ServicePreset] {
        MacHybridRefineClient.isAppleOnDeviceSupportedOnCurrentOS
            ? ServicePreset.macPresets
            : ServicePreset.macPresets.filter { $0 != .appleOnDevice }
    }

    init(configManager: ServiceConfigManager) {
        self.configManager = configManager
        let active = configManager.activeConfig
        _provider = State(initialValue: active.provider)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _apiKey = State(initialValue: configManager.readAPIKey() ?? "")
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Picker("Provider", selection: $provider) {
                        ForEach(availableProviders, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: provider) { _, newKind in
                        discoveredModels = []
                        applyDefaultIfPlaceholder(for: newKind)
                    }

                    Menu("Presets") {
                        ForEach(availablePresets) { preset in
                            Button(preset.displayName) {
                                applyPreset(preset)
                            }
                        }
                    }
                    .fixedSize()
                }

                if provider == .appleOnDevice {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Runs 100% on-device via Apple FoundationModels (macOS 26+).", systemImage: "cpu")
                            .font(.callout)
                        Text("Zero network traffic, no API key, no model download required.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    TextField("Server URL", text: $baseURLString, prompt: Text("http://127.0.0.1:11434"))
                        .textFieldStyle(.roundedBorder)

                    HStack(spacing: 8) {
                        TextField("Model Name", text: $modelName, prompt: Text("gemma4:e4b"))
                            .textFieldStyle(.roundedBorder)

                        Button(action: fetchModels) {
                            if isLoadingModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Fetch Models", systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(isLoadingModels)
                    }

                    if !discoveredModels.isEmpty {
                        Picker("Available Models", selection: $modelName) {
                            ForEach(discoveredModels) { model in
                                Text(model.displayLabel).tag(model.id)
                            }
                        }
                    }

                    SecureField("API Key (Optional, stored in Keychain)", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                }
            } header: {
                Text("Model Provider")
            }

            Section("Active Service") {
                LabeledContent("Endpoint", value: configManager.activeConfig.displayDestination)
                LabeledContent("Model", value: configManager.activeConfig.modelName)
            }

            if let statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? Color.red : Color.green)
                    Text(statusMessage)
                        .font(.callout)
                        .foregroundStyle(isError ? Color.red : Color.primary)
                }
            }

            HStack {
                Button("Reset External Consents") {
                    configManager.resetConsents()
                    isError = false
                    statusMessage = "Cleared saved external service approvals."
                }
                Spacer()
                Button(action: testAndSave) {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Test & Save")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting)
            }

            Text("Connection test must succeed before switching services. SmallDiff never saves your original or refined text.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 450)
        .padding()
        .task {
            // Auto-discover installed local Ollama models on open so users can pick without typing.
            if provider == .ollama,
               let url = ServiceConfig(provider: provider, baseURLString: baseURLString, modelName: modelName).normalizedBaseURL,
               EndpointTrust.classify(url: url) == .loopback {
                fetchModels(silentOnFailure: true)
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
        if cfg.provider == .ollama {
            fetchModels(silentOnFailure: true)
        }
    }

    private func applyDefaultIfPlaceholder(for kind: ProviderKind) {
        switch kind {
        case .ollama:
            if baseURLString == ServiceConfig.iOSDefault.baseURLString || baseURLString == "apple://on-device" {
                baseURLString = ServiceConfig.macOSDefault.baseURLString
                modelName = ServiceConfig.macOSDefault.modelName
            }
        case .openAICompatible:
            if baseURLString == ServiceConfig.macOSDefault.baseURLString || baseURLString == "apple://on-device" {
                baseURLString = ServiceConfig.iOSDefault.baseURLString
                modelName = ServiceConfig.iOSDefault.modelName
            }
        case .appleOnDevice:
            baseURLString = "apple://on-device"
            modelName = "Apple System Language Model"
        }
    }

    private func fetchModels() {
        fetchModels(silentOnFailure: false)
    }

    private func fetchModels(silentOnFailure: Bool) {
        isLoadingModels = true
        if !silentOnFailure {
            statusMessage = nil
        }
        let draft = ServiceConfig(provider: provider, baseURLString: baseURLString, modelName: modelName)
        let key = apiKey
        Task {
            let result = await configManager.fetchAvailableModels(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                isLoadingModels = false
                switch result {
                case .success(let models):
                    discoveredModels = models
                    if let first = models.first, !models.contains(where: { $0.id == modelName }) {
                        if modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || silentOnFailure {
                            modelName = first.id
                        }
                    }
                    if !silentOnFailure {
                        isError = models.isEmpty
                        statusMessage = models.isEmpty
                            ? "Connected, but no models were returned."
                            : "Found \(models.count) available model(s)."
                    }
                case .failure(let error):
                    if !silentOnFailure {
                        isError = true
                        statusMessage = error.userMessage
                    }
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
            modelName: modelName
        )
        let key = apiKey
        Task {
            let result = await configManager.testAndApply(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let info):
                    isError = false
                    statusMessage = "\(info.detail) Service switched."
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active service unchanged."
                }
            }
        }
    }
}
