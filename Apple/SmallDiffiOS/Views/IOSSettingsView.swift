import SwiftUI
import SmallDiffCore

struct IOSSettingsView: View {
    let configManager: ServiceConfigManager

    @State private var provider: ProviderKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    init(configManager: ServiceConfigManager) {
        self.configManager = configManager
        let active = configManager.activeConfig
        _provider = State(initialValue: active.provider)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _apiKey = State(initialValue: configManager.readAPIKey() ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Model Service") {
                    Picker("Provider", selection: $provider) {
                        ForEach(ProviderKind.allCases, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: provider) { _, newKind in
                        if newKind == .ollama && baseURLString == ServiceConfig.iOSDefault.baseURLString {
                            baseURLString = "http://192.168.1.10:11434"
                            modelName = "llama3.2"
                        } else if newKind == .openAICompatible && baseURLString.contains(":11434") {
                            baseURLString = ServiceConfig.iOSDefault.baseURLString
                            modelName = ServiceConfig.iOSDefault.modelName
                        }
                    }

                    TextField("Server URL", text: $baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Model Name", text: $modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("API Key (Optional, Keychain)", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if provider == .ollama {
                    Section("Mac LAN Ollama Setup") {
                        Text("Run Ollama on your Mac bound to your LAN interface (for example `OLLAMA_HOST=0.0.0.0:11434 ollama serve` or enable 'Expose Ollama to the network' in Ollama Settings), then enter `http://<Mac-LAN-IP>:11434`.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Tapping Test & Save below also triggers iOS's Local Network permission prompt in the foreground so the keyboard extension can reach your Mac.")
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
                            .foregroundStyle(isError ? .red : .green)
                    }
                } footer: {
                    Text("If connection test fails, your active service is kept unchanged.")
                }

                Section("Active Service") {
                    LabeledContent("Provider", value: configManager.activeConfig.provider.displayName)
                    LabeledContent("Endpoint", value: configManager.activeConfig.displayDestination)
                    LabeledContent("Model", value: configManager.activeConfig.modelName)
                }

                Section("Privacy") {
                    Button("Reset External Service Consents", role: .destructive) {
                        configManager.resetConsents()
                        isError = false
                        statusMessage = "External service approvals cleared."
                    }
                }
            }
            .navigationTitle("Model Settings")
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
            // For LAN Ollama URLs, run foreground Local Network probe first (Apple TN3179).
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
                    // Proceed to full HTTP test so exact error reason is reported consistently.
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
