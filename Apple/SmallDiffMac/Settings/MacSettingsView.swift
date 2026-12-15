import AppKit
import SwiftUI
import SmallDiffCore

private enum CloudRefinePreset: String, CaseIterable, Identifiable {
    case gemini
    case openAI
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openAI: return "OpenAI"
        case .custom: return "Custom"
        }
    }

    static func infer(from baseURL: String) -> CloudRefinePreset {
        let lower = baseURL.lowercased()
        if lower.contains("googleapis.com") { return .gemini }
        if lower.contains("api.openai.com") { return .openAI }
        return .custom
    }
}

/// Distilled macOS Refine settings panel.
/// Eliminates duplicate Presets menu, redundant Currently Active card, and empty Ollama API Key field;
/// shares the exact pinned `.bar` footer rhythm of `MacVoiceSettingsView`.
struct MacSettingsView: View {
    let configManager: ServiceConfigManager
    let voiceConfigManager: VoiceConfigManager?
    @Binding var defaultStyle: RefineStyle
    var onOpenTryIt: (() -> Void)? = nil
    var onActiveConfigUpdated: (() -> Void)? = nil

    @State private var provider: ProviderKind
    @State private var cloudPreset: CloudRefinePreset
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
    @State private var showAdvanced = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var appleAvailability: AppleOnDeviceAvailability = MacHybridRefineClient.appleOnDeviceAvailability

    init(
        configManager: ServiceConfigManager,
        voiceConfigManager: VoiceConfigManager? = nil,
        defaultStyle: Binding<RefineStyle>? = nil,
        onOpenTryIt: (() -> Void)? = nil,
        onActiveConfigUpdated: (() -> Void)? = nil
    ) {
        self.configManager = configManager
        self.voiceConfigManager = voiceConfigManager
        self._defaultStyle = defaultStyle ?? Binding(
            get: { configManager.activeConfig.defaultStyle },
            set: { configManager.updateDefaultStyle($0) }
        )
        self.onOpenTryIt = onOpenTryIt
        self.onActiveConfigUpdated = onActiveConfigUpdated

        let active = configManager.activeConfig
        _provider = State(initialValue: active.provider)
        _cloudPreset = State(initialValue: CloudRefinePreset.infer(from: active.baseURLString))
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _apiKey = State(initialValue: configManager.readAPIKey() ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    providerCardPicker
                    styleRowCard

                    if provider == .appleOnDevice {
                        appleOnDeviceCard
                    } else if provider == .ollama {
                        ollamaCard
                    } else {
                        cloudAPICard
                    }

                    advancedCard

                    if let statusMessage {
                        statusBanner(message: statusMessage, isError: isError)
                    }
                }
                .padding(SmallDiffTokens.Spacing.pagePadding)
            }

            Divider()

            HStack {
                if let onOpenTryIt {
                    Button("Try It…", action: onOpenTryIt)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                Spacer()

                Button(action: testAndSave) {
                    if isTesting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Testing…")
                        }
                    } else {
                        Text(provider == .appleOnDevice ? "Use On-Device" : "Test & Save")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting)
            }
            .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .task {
            appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
        }
    }

    // MARK: - 3-Engine Card Picker

    private var providerCardPicker: some View {
        HStack(spacing: 10) {
            providerCard(
                kind: .appleOnDevice,
                title: "Apple Intelligence",
                subtitle: appleAvailability.isReady ? "On-Device" : appleAvailability.badgeText,
                icon: "cpu"
            )

            providerCard(
                kind: .ollama,
                title: "Local Ollama",
                subtitle: "On-Device",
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
            VStack(alignment: .leading, spacing: 4) {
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
                isSelected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor),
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

    // MARK: - Default Style

    private var styleRowCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text("Default Style")
                    .font(.subheadline.weight(.medium))
                Text(defaultStyle.shortDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Picker("", selection: $defaultStyle) {
                ForEach(RefineStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 152)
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

    // MARK: - Provider-Specific Minimal Forms

    private var appleOnDeviceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Apple Intelligence", systemImage: "cpu")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(appleAvailability.badgeText)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        (appleAvailability.isReady ? Color.green : Color.orange).opacity(0.15),
                        in: Capsule()
                    )
                    .foregroundStyle(appleAvailability.isReady ? Color.green : Color.orange)
            }

            Text(appleAvailability.detailMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !appleAvailability.isReady {
                HStack(spacing: 8) {
                    if appleAvailability.canOpenAppleIntelligenceSettings {
                        Button("Open Settings") {
                            MacHybridRefineClient.openAppleIntelligenceSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Button("Re-check") {
                        appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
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

    private var ollamaCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Model")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("gemma4:e4b", text: $modelName)
                    .textFieldStyle(.roundedBorder)

                Button(action: fetchModels) {
                    if isLoadingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingModels)
                .help("Fetch installed Ollama models")
            }

            if !discoveredModels.isEmpty {
                Picker("Installed Models", selection: $modelName) {
                    ForEach(discoveredModels) { model in
                        Text(model.displayLabel).tag(model.id)
                    }
                }
                .font(.caption)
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

    private var cloudAPICard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("", selection: $cloudPreset) {
                ForEach(CloudRefinePreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: cloudPreset) { _, next in
                applyCloudPreset(next)
            }

            if cloudPreset == .custom {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Server URL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("https://api.example.com/v1", text: $baseURLString)
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Model")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("model-id", text: $modelName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3.5) {
                Text(cloudPreset == .gemini ? "Gemini API Key" : (cloudPreset == .openAI ? "OpenAI API Key" : "API Key"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                SecureField(
                    cloudPreset == .gemini
                        ? "AIza… (shared automatically with SayKey Voice)"
                        : (cloudPreset == .openAI ? "sk-…" : "Paste API Key (stored in Keychain)"),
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

    // MARK: - Advanced Disclosure

    private var advancedCard: some View {
        DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 10) {
                if provider == .ollama {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Server URL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("http://127.0.0.1:11434", text: $baseURLString)
                            .textFieldStyle(.roundedBorder)
                    }
                } else if provider == .openAICompatible && cloudPreset != .custom {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Server URL")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("https://generativelanguage.googleapis.com/v1beta/openai", text: $baseURLString)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Model")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                TextField("gemini-3.8-flash", text: $modelName)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 146)
                                Button(action: fetchModels) {
                                    if isLoadingModels {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isLoadingModels)
                            }
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Reset Cloud Consents", role: .destructive) {
                        configManager.resetConsents()
                        voiceConfigManager?.resetConsents()
                        isError = false
                        statusMessage = "Cleared saved cloud approvals."
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.medium))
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

    private func statusBanner(message: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.green)
                .padding(.top, 1)
            Text(message)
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

    // MARK: - Actions

    private func selectProvider(_ newKind: ProviderKind) {
        provider = newKind
        discoveredModels = []
        statusMessage = nil
        switch newKind {
        case .appleOnDevice:
            baseURLString = ServiceConfig.appleOnDeviceDefault.baseURLString
            modelName = ServiceConfig.appleOnDeviceDefault.modelName
            appleAvailability = MacHybridRefineClient.appleOnDeviceAvailability
        case .ollama:
            if !baseURLString.contains(":11434") {
                baseURLString = ServiceConfig.macOSDefault.baseURLString
                modelName = ServiceConfig.macOSDefault.modelName
            }
        case .openAICompatible:
            if baseURLString == "apple://on-device" || baseURLString.contains(":11434") || baseURLString.isEmpty {
                cloudPreset = .gemini
                applyCloudPreset(.gemini)
            } else {
                cloudPreset = CloudRefinePreset.infer(from: baseURLString)
            }
        }
    }

    private func applyCloudPreset(_ preset: CloudRefinePreset) {
        discoveredModels = []
        statusMessage = nil
        switch preset {
        case .gemini:
            baseURLString = ServicePreset.googleGemini.config.baseURLString
            modelName = ServicePreset.googleGemini.config.modelName
        case .openAI:
            baseURLString = ServicePreset.openAI.config.baseURLString
            modelName = ServicePreset.openAI.config.modelName
        case .custom:
            break
        }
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
            let result = await configManager.fetchAvailableModels(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                guard provider == targetProvider && baseURLString == targetURL else { return }
                isLoadingModels = false
                switch result {
                case .success(let models):
                    discoveredModels = models
                    if let first = models.first, !models.contains(where: { $0.id == modelName }) {
                        if modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            modelName = first.id
                        }
                    }
                    isError = models.isEmpty
                    statusMessage = models.isEmpty
                        ? "Connected, but no models were returned."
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
            defaultStyle: defaultStyle,
            proactiveEnabled: configManager.activeConfig.proactiveEnabled && (provider == .appleOnDevice || (ServiceConfig(provider: provider, baseURLString: baseURLString, modelName: modelName).normalizedBaseURL.map { EndpointTrust.classify(url: $0) == .loopback } ?? false))
        )
        let key = provider == .openAICompatible ? apiKey : (configManager.readAPIKey() ?? "")

        Task {
            let result = await configManager.testAndApply(draftConfig: draft, draftAPIKey: key)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let info):
                    isError = false
                    statusMessage = info.detail
                    onActiveConfigUpdated?()
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active service unchanged."
                }
            }
        }
    }
}
