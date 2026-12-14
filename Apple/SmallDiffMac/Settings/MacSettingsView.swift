import AppKit
import SwiftUI
import SmallDiffCore

struct MacSettingsView: View {
    let configManager: ServiceConfigManager
    var onActiveConfigUpdated: (() -> Void)? = nil

    @State private var provider: ProviderKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var appleAvailability: AppleOnDeviceAvailability = MacHybridRefineClient.appleOnDeviceAvailability

    private var availablePresets: [ServicePreset] {
        MacHybridRefineClient.isAppleOnDeviceSupportedOnCurrentOS
            ? ServicePreset.macPresets
            : ServicePreset.macPresets.filter { $0 != .appleOnDevice }
    }

    init(configManager: ServiceConfigManager, onActiveConfigUpdated: (() -> Void)? = nil) {
        self.configManager = configManager
        self.onActiveConfigUpdated = onActiveConfigUpdated
        let active = configManager.activeConfig
        _provider = State(initialValue: active.provider)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _apiKey = State(initialValue: configManager.readAPIKey() ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                providerCardPicker

                if provider == .appleOnDevice {
                    appleOnDeviceSection
                } else {
                    networkEndpointSection
                }

                activeServiceSummary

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
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (isError ? Color.red : Color.green).opacity(0.08),
                        in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                    )
                }

                HStack {
                    Button("Reset External Consents") {
                        configManager.resetConsents()
                        isError = false
                        statusMessage = "Cleared saved external service approvals."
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
                            Text(provider == .appleOnDevice ? "Verify & Use On-Device" : "Test & Save")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isTesting)
                }

                Text("Connection test must succeed before switching. API keys are stored in Keychain; text is never saved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SmallDiffTokens.Spacing.pagePadding)
        }
        .task {
            appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
            if provider == .ollama,
               let url = ServiceConfig(provider: provider, baseURLString: baseURLString, modelName: modelName).normalizedBaseURL,
               EndpointTrust.classify(url: url) == .loopback {
                fetchModels(silentOnFailure: true)
            }
        }
    }

    private var providerCardPicker: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Choose Engine")
                    .font(.headline)
                Spacer()
                Menu("Presets") {
                    ForEach(availablePresets) { preset in
                        Button(preset.displayName) {
                            applyPreset(preset)
                        }
                    }
                }
                .fixedSize()
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                providerCard(
                    kind: .appleOnDevice,
                    title: "Apple Intelligence",
                    subtitle: appleAvailability.isReady ? "On-Device • Ready" : appleAvailability.badgeText,
                    icon: "cpu"
                )

                providerCard(
                    kind: .ollama,
                    title: "Local Ollama",
                    subtitle: "On-Device • Local",
                    icon: "desktopcomputer"
                )

                providerCard(
                    kind: .openAICompatible,
                    title: "Cloud API",
                    subtitle: "Gemini / OpenAI",
                    icon: "sparkles"
                )
            }
        }
    }

    private func providerCard(
        kind: ProviderKind,
        title: String,
        subtitle: String,
        icon: String
    ) -> some View {
        let isSelected = provider == kind
        return Button {
            selectProvider(kind)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? Color.accentColor.opacity(0.11)
                    : Color(nsColor: .controlBackgroundColor),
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

    private var appleOnDeviceSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Apple Intelligence (FoundationModels)", systemImage: "cpu")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(appleAvailability.badgeText)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (appleAvailability.isReady ? Color.green : Color.orange).opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(appleAvailability.isReady ? Color.green : Color.orange)
            }

            Text(appleAvailability.detailMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if appleAvailability.canOpenAppleIntelligenceSettings {
                    Button("Open Apple Intelligence Settings") {
                        MacHybridRefineClient.openAppleIntelligenceSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Re-check Availability") {
                    appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !appleAvailability.isReady {
                    Button("Use Local Ollama Instead") {
                        selectProvider(.ollama)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(SmallDiffTokens.Spacing.cardPadding)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var networkEndpointSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Server URL")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("http://127.0.0.1:11434", text: $baseURLString)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Model Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("gemma4:e4b", text: $modelName)
                        .textFieldStyle(.roundedBorder)

                    Button(action: fetchModels) {
                        HStack(spacing: 5) {
                            if isLoadingModels {
                                ProgressView().controlSize(.small)
                                Text("Fetching…")
                            } else {
                                Image(systemName: "arrow.clockwise")
                                Text("Fetch Models")
                            }
                        }
                        .frame(minWidth: 96)
                    }
                    .disabled(isLoadingModels)
                }
            }

            if !discoveredModels.isEmpty {
                Picker("Installed / Available Models", selection: $modelName) {
                    ForEach(discoveredModels) { model in
                        Text(model.displayLabel).tag(model.id)
                    }
                }
            } else if provider == .ollama {
                Text("Recommended for Apple Silicon: `ollama pull gemma4:e4b` (fast) or `qwen3.5:9b` (16 GB+).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(baseURLString.lowercased().contains("googleapis.com")
                     ? "Gemini API Key (shared with SayKey Voice)"
                     : "API Key (Optional, stored in Keychain)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                SecureField(
                    baseURLString.lowercased().contains("googleapis.com")
                        ? "Paste Google AI Studio key (AIza…)"
                        : "Leave empty for local Ollama",
                    text: $apiKey
                )
                .textFieldStyle(.roundedBorder)
            }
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
    }

    private var activeServiceSummary: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Currently Active")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(configManager.activeConfig.provider.displayName)  •  \(configManager.activeConfig.modelName)")
                    .font(.callout.weight(.medium))
            }
            Spacer()
            Text(configManager.activeConfig.displayDestination)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(11)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func selectProvider(_ newKind: ProviderKind) {
        provider = newKind
        discoveredModels = []
        statusMessage = nil
        applyDefaultIfPlaceholder(for: newKind)
        if newKind == .appleOnDevice {
            appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
        } else if newKind == .ollama {
            fetchModels(silentOnFailure: true)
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
        } else if cfg.provider == .appleOnDevice {
            appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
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
            baseURLString = ServiceConfig.appleOnDeviceDefault.baseURLString
            modelName = ServiceConfig.appleOnDeviceDefault.modelName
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
        let targetProvider = provider
        let targetURL = baseURLString
        let draft = ServiceConfig(
            provider: targetProvider,
            baseURLString: targetURL,
            modelName: modelName,
            defaultStyle: configManager.activeConfig.defaultStyle
        )
        let key = apiKey
        Task {
            let result = await configManager.fetchAvailableModels(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                guard provider == targetProvider && baseURLString == targetURL else { return }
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
            modelName: modelName,
            defaultStyle: configManager.activeConfig.defaultStyle,
            proactiveEnabled: configManager.activeConfig.proactiveEnabled
        )
        let key = apiKey
        Task {
            let result = await configManager.testAndApply(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let info):
                    isError = false
                    statusMessage = "\(info.detail) Service active."
                    onActiveConfigUpdated?()
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active service unchanged."
                }
            }
        }
    }
}
