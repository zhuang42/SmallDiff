import SwiftUI
import SmallDiffCore

struct MacSettingsView: View {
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
        Form {
            Section("Model Provider") {
                Picker("Provider", selection: $provider) {
                    ForEach(ProviderKind.allCases, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: provider) { _, newKind in
                    if newKind == .ollama && baseURLString == ServiceConfig.iOSDefault.baseURLString {
                        baseURLString = ServiceConfig.macOSDefault.baseURLString
                        modelName = ServiceConfig.macOSDefault.modelName
                    } else if newKind == .openAICompatible && baseURLString == ServiceConfig.macOSDefault.baseURLString {
                        baseURLString = ServiceConfig.iOSDefault.baseURLString
                        modelName = ServiceConfig.iOSDefault.modelName
                    }
                }

                TextField("Server URL", text: $baseURLString, prompt: Text("http://127.0.0.1:11434"))
                    .textFieldStyle(.roundedBorder)

                TextField("Model Name", text: $modelName, prompt: Text("llama3.2"))
                    .textFieldStyle(.roundedBorder)

                SecureField("API Key (Optional, stored in Keychain)", text: $apiKey)
                    .textFieldStyle(.roundedBorder)
            }

            Section("Active Service") {
                LabeledContent("Endpoint", value: configManager.activeConfig.displayDestination)
                LabeledContent("Model", value: configManager.activeConfig.modelName)
            }

            if let statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .red : .green)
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
        .frame(width: 480, height: 390)
        .padding()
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
