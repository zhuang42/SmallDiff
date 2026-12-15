import SwiftUI
import SmallDiffCore

/// Distilled macOS SayKey Voice settings panel.
/// Shows only the 2 focused engines + 1 API key field (when online), with Custom Vocabulary
/// in a clean sheet and low-frequency knobs tucked inside Advanced.
struct MacVoiceSettingsView: View {
    let voiceConfigManager: VoiceConfigManager
    let refineConfigManager: ServiceConfigManager
    var onVoiceConfigUpdated: (() -> Void)? = nil

    @State private var engine: VoiceEngineKind
    @State private var baseURLString: String
    @State private var modelName: String
    @State private var transcriptionMode: VoiceTranscriptionMode
    @State private var simplifiedChinesePreferred: Bool
    @State private var dedicatedAPIKey: String
    @State private var lexicon: [VoiceLexiconEntry]

    @State private var showLexiconSheet = false
    @State private var showAdvanced = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    private static let macPresets: [VoiceServicePreset] = VoiceServicePreset.focusedPresets

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        onVoiceConfigUpdated: (() -> Void)? = nil
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self.onVoiceConfigUpdated = onVoiceConfigUpdated

        let active = voiceConfigManager.activeConfig
        _engine = State(initialValue: active.engine)
        _baseURLString = State(initialValue: active.baseURLString)
        _modelName = State(initialValue: active.modelName)
        _transcriptionMode = State(initialValue: active.transcriptionMode)
        _simplifiedChinesePreferred = State(initialValue: active.simplifiedChinesePreferred)
        _dedicatedAPIKey = State(initialValue: voiceConfigManager.readDedicatedVoiceAPIKey() ?? "")
        _lexicon = State(initialValue: active.lexicon)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    enginePicker
                    credentialSection
                    utilitySection

                    if let statusMessage {
                        statusBanner(message: statusMessage, isError: isError)
                    }
                }
                .padding(SmallDiffTokens.Spacing.pagePadding)
            }

            Divider()

            HStack {
                Spacer()
                Button(action: testAndSave) {
                    if isTesting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Testing…")
                        }
                    } else {
                        Text(engine.requiresNetwork ? "Test & Save" : "Use On-Device")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting)
            }
            .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .sheet(isPresented: $showLexiconSheet) {
            MacLexiconSheetView(
                voiceConfigManager: voiceConfigManager,
                lexicon: $lexicon,
                onUpdated: { onVoiceConfigUpdated?() }
            )
        }
    }

    // MARK: - 2-Engine Picker

    private var enginePicker: some View {
        HStack(spacing: 10) {
            ForEach(Self.macPresets) { preset in
                let isSelected = isPresetSelected(preset)
                Button {
                    applyPreset(preset)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: preset == .geminiLive1 ? "waveform.circle.fill" : "cpu")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset == .geminiLive1 ? "Google Gemini Live 1" : "Apple On-Device")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(preset == .geminiLive1 ? "Real-time ZH+EN · Voice Edit" : "100% Offline · No Key")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 10)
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
        }
    }

    // MARK: - Credentials / Offline Note

    @ViewBuilder
    private var credentialSection: some View {
        if engine.requiresNetwork {
            VStack(alignment: .leading, spacing: 5) {
                Text(engine.keyLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                SecureField(
                    engine.isGoogleGemini
                        ? "AIza… (shared automatically with Gemini Refine)"
                        : "Paste API Key (stored in Keychain)",
                    text: $dedicatedAPIKey
                )
                .textFieldStyle(.roundedBorder)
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
        } else {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.green)
                Text("100% offline via Apple SpeechAnalyzer / Speech. Audio never leaves your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.green.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.22), lineWidth: 1)
            )
        }
    }

    // MARK: - Progressive Disclosure (Custom Vocabulary Sheet + Advanced)

    private var utilitySection: some View {
        VStack(spacing: 10) {
            Button {
                showLexiconSheet = true
            } label: {
                HStack {
                    Text("Custom Vocabulary")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(lexicon.isEmpty ? "None" : "\(lexicon.count) \(lexicon.count == 1 ? "term" : "terms")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider()

            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    if engine.supportsSmartMode {
                        HStack {
                            Text("Output Mode")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: $transcriptionMode) {
                                ForEach(VoiceTranscriptionMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 152)
                        }
                    }

                    HStack {
                        Text("Simplified Chinese (简体中文)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("", isOn: $simplifiedChinesePreferred)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }

                    if engine.requiresNetwork {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Endpoint URL")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("https://generativelanguage.googleapis.com", text: $baseURLString)
                                    .textFieldStyle(.roundedBorder)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Model")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("gemini-transcribe-live-1", text: $modelName)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 184)
                            }
                        }
                    }

                    HStack {
                        Spacer()
                        Button("Reset Cloud Consents", role: .destructive) {
                            voiceConfigManager.resetConsents()
                            refineConfigManager.resetConsents()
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
        }
        .padding(13)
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

    // MARK: - Helpers & Actions

    private func isPresetSelected(_ preset: VoiceServicePreset) -> Bool {
        switch preset {
        case .geminiLive1: return engine == .geminiLive
        case .geminiTranscribe1: return engine == .geminiTranscribe
        case .openAIGPTTranscribe: return engine == .openAITranscribe
        case .groqWhisper: return engine == .openAICompatibleASR
        case .appleOnDeviceOffline: return engine == .appleOnDevice
        }
    }

    private func applyPreset(_ preset: VoiceServicePreset) {
        let updated = preset.config(preserving: draftConfig)
        engine = updated.engine
        baseURLString = updated.baseURLString
        modelName = updated.modelName
        transcriptionMode = updated.transcriptionMode
        statusMessage = nil
    }

    private var draftConfig: VoiceServiceConfig {
        VoiceServiceConfig(
            engine: engine,
            baseURLString: baseURLString,
            modelName: modelName,
            transcriptionMode: transcriptionMode,
            simplifiedChinesePreferred: simplifiedChinesePreferred,
            reuseRefineAPIKey: true,
            autoShareToKeyboard: true,
            timeoutSeconds: 25,
            lexicon: lexicon,
            triggerMode: voiceConfigManager.activeConfig.triggerMode
        )
    }

    private func testAndSave() {
        isTesting = true
        statusMessage = nil
        let draft = draftConfig
        let key = dedicatedAPIKey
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
                    onVoiceConfigUpdated?()
                case .failure(let error):
                    isError = true
                    statusMessage = "\(error.userMessage) Active voice engine unchanged."
                }
            }
        }
    }
}

// MARK: - Custom Vocabulary Sheet

private struct MacLexiconSheetView: View {
    let voiceConfigManager: VoiceConfigManager
    @Binding var lexicon: [VoiceLexiconEntry]
    let onUpdated: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var newTermInput = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Vocabulary")
                        .font(.headline)
                    Text("Up to 1,000 terms at zero extra Gemini token cost.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(14)
            .background(.bar)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    TextField("Add name, project, or term (e.g. SmallDiff, 蓝舟)…", text: $newTermInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addTerm)
                    Button("Add", action: addTerm)
                        .buttonStyle(.bordered)
                        .disabled(newTermInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if lexicon.isEmpty {
                    VStack(spacing: 10) {
                        Text("No custom terms yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Add Starter Terms") {
                            voiceConfigManager.installStarterLexiconIfEmpty()
                            lexicon = voiceConfigManager.activeConfig.lexicon
                            onUpdated()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(lexicon) { entry in
                                HStack(spacing: 6) {
                                    Text(entry.canonical)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Button {
                                        voiceConfigManager.removeLexiconTerm(id: entry.id)
                                        lexicon = voiceConfigManager.activeConfig.lexicon
                                        onUpdated()
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 440, height: 320)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func addTerm() {
        let trimmed = newTermInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        voiceConfigManager.addLexiconTerm(trimmed, allowCloud: true)
        lexicon = voiceConfigManager.activeConfig.lexicon
        newTermInput = ""
        onUpdated()
    }
}
