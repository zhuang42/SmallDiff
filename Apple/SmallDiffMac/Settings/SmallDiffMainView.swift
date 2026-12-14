import AppKit
import SwiftUI
import SmallDiffCore

enum SmallDiffMainTab: String, CaseIterable, Identifiable {
    case overview
    case voice
    case playground
    case model

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Status"
        case .voice: return "Voice"
        case .playground: return "Try It"
        case .model: return "Model"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "checkmark.shield"
        case .voice: return "mic.fill"
        case .playground: return "text.badge.checkmark"
        case .model: return "cpu"
        }
    }
}

struct SmallDiffMainView: View {
    @Bindable var coordinator: SmallDiffMacCoordinator
    var initialWorkbenchDraft: String? = nil
    var initialWorkbenchStyle: RefineStyle? = nil
    var initialWorkbenchOutcome: RefineOutcome? = nil
    var initialWorkbenchLatencyMs: Int? = nil
    @State private var showTroubleshooting = false

    var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
            Divider()

            Group {
                switch coordinator.selectedMainTab {
                case .overview:
                    statusTab
                case .voice:
                    MacVoiceSettingsView(
                        voiceConfigManager: coordinator.voiceConfigManager,
                        refineConfigManager: coordinator.configManager,
                        onVoiceConfigUpdated: { coordinator.handleVoiceConfigUpdated() }
                    )
                case .playground:
                    TryItPlaygroundView(
                        coordinator: coordinator,
                        initialDraft: initialWorkbenchDraft ?? "Please help me review this PR when you are convenient.",
                        initialStyle: initialWorkbenchStyle ?? .native,
                        initialOutcome: initialWorkbenchOutcome,
                        initialLatencyMs: initialWorkbenchLatencyMs
                    )
                case .model:
                    MacSettingsView(
                        configManager: coordinator.configManager,
                        onActiveConfigUpdated: { coordinator.handleActiveConfigUpdated() }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 580, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                appIconThumbnail(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("SmallDiff")
                            .font(.system(size: 14, weight: .semibold))
                        Text("v\(coordinator.appVersion)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.13), in: Capsule())
                    }
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)
                        Text(coordinator.menuStatusHeadline)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            Picker("", selection: $coordinator.selectedMainTab) {
                ForEach(SmallDiffMainTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.systemImage)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 332)
        }
        .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var statusDotColor: Color {
        if !coordinator.isAccessibilityTrusted { return .orange }
        return coordinator.isEnabled ? .green : .secondary
    }

    private var statusTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                accessibilitySection
                activeEngineRow
                preferencesGroup
                footerHint
            }
            .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
            .padding(.vertical, 12)
        }
    }

    private var accessibilitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: accessibilityIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(coordinator.isAccessibilityTrusted ? Color.green : Color.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text(accessibilityHeadline)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(accessibilityDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if coordinator.isAccessibilityTrusted {
                    Text("Active")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.15), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            if !coordinator.isAccessibilityTrusted {
                HStack(spacing: 8) {
                    if coordinator.trustStatus == .staleAfterUpdate {
                        Button("Open System Settings") {
                            AccessibilityPermissions.openSystemSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Enable Accessibility") {
                            _ = AccessibilityPermissions.isTrusted(prompt: true)
                            coordinator.refreshAccessibilityTrust()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Open System Settings") {
                            AccessibilityPermissions.openSystemSettings()
                        }
                        .buttonStyle(.bordered)
                    }

                    Button("Re-check") {
                        coordinator.refreshAccessibilityTrust()
                    }
                    .buttonStyle(.bordered)
                }

                DisclosureGroup("Already enabled in System Settings?", isExpanded: $showTroubleshooting) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Ad-hoc beta updates can change the app signature while System Settings keeps an older toggle ON. Reset the stale entry or relaunch SmallDiff:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("Reset Stale Toggle & Re-add") {
                                AccessibilityPermissions.resetStaleGrantAndPrompt()
                                coordinator.refreshAccessibilityTrust()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("Relaunch SmallDiff") {
                                AccessibilityPermissions.relaunchCurrentApp()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(
                    coordinator.isAccessibilityTrusted ? Color.primary.opacity(0.08) : Color.orange.opacity(0.35),
                    lineWidth: 1
                )
        )
    }

    private var accessibilityHeadline: String {
        switch coordinator.trustStatus {
        case .trusted:
            return "Accessibility Access Granted"
        case .untrusted:
            return "Enable Accessibility Access"
        case .staleAfterUpdate:
            return "Refresh Accessibility After Update"
        }
    }

    private var accessibilityIcon: String {
        switch coordinator.trustStatus {
        case .trusted: return "checkmark.shield.fill"
        case .untrusted: return "hand.raised.circle.fill"
        case .staleAfterUpdate: return "arrow.triangle.2.circlepath.circle.fill"
        }
    }

    private var accessibilityDetail: String {
        switch coordinator.trustStatus {
        case .trusted:
            return "Detects editable text selections across macOS apps and always ignores password fields."
        case .untrusted:
            return "Needed so SmallDiff can read only your selected text on Refine and replace it after you confirm."
        case .staleAfterUpdate:
            return "macOS cached an older beta signature. Re-toggle SmallDiff in Privacy & Security → Accessibility."
        }
    }

    private var activeEngineRow: some View {
        HStack(spacing: 12) {
            Image(systemName: coordinator.activeConfig.provider == .appleOnDevice ? "cpu" : "desktopcomputer")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(
                    Color.accentColor.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control + 1, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(coordinator.shortActiveModelLabel)
                        .font(.system(size: 13.5, weight: .semibold))
                    if !coordinator.activeConfig.provider.requiresNetworkEndpoint || coordinator.isActiveEndpointLocal {
                        Text("On-Device")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(0.15), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text(coordinator.activeConfig.displayDestination)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if coordinator.isAccessibilityTrusted {
                Button("Try It") {
                    coordinator.selectedMainTab = .playground
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button("Try It") {
                    coordinator.selectedMainTab = .playground
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button("Model…") {
                coordinator.selectedMainTab = .model
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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

    private var preferencesGroup: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Default Style")
                        .font(.subheadline.weight(.medium))
                    Text(coordinator.activeConfig.defaultStyle.shortDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { coordinator.activeConfig.defaultStyle },
                    set: { coordinator.setDefaultStyle($0) }
                )) {
                    ForEach(RefineStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 152)
            }

            Divider()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text("Proactive Suggestions")
                            .font(.subheadline.weight(.medium))
                        Text("Beta")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(coordinator.isActiveEndpointLocal
                         ? "Quietly floats a chip after you pause on a sentence (on-device only; vanishes as you type)."
                         : "Requires an on-device model (Apple Intelligence or local Ollama) for privacy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { coordinator.activeConfig.proactiveEnabled && coordinator.isActiveEndpointLocal },
                    set: { coordinator.setProactiveEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!coordinator.isActiveEndpointLocal || !coordinator.isEnabled)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Selection Refine Pill")
                        .font(.subheadline.weight(.medium))
                    Text("Show a floating Refine pill whenever you highlight editable English text.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $coordinator.isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Launch at Login")
                        .font(.subheadline.weight(.medium))
                    Text("Keep SmallDiff available in the menu bar when you sign in.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { coordinator.launchAtLogin },
                    set: { coordinator.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Global Shortcuts")
                        .font(.subheadline.weight(.medium))
                    Text(voiceShortcutSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                HStack(spacing: 5) {
                    Text("⌥ ⇧ R")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            Color.secondary.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control - 1, style: .continuous)
                        )
                    HStack(spacing: 3.5) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(coordinator.activeVoiceConfig.triggerMode.shortKeyLabel)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        Color.secondary.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control - 1, style: .continuous)
                    )
                }
            }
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

    private var voiceShortcutSummary: String {
        switch coordinator.activeVoiceConfig.triggerMode {
        case .holdRightOption:
            return "Refine selection (⌥⇧R) · Hold Right ⌥ to dictate (or ⌥⇧V toggle)."
        case .holdFn:
            return "Refine selection (⌥⇧R) · Hold Fn to dictate (or ⌥⇧V toggle)."
        case .toggleShortcutOnly:
            return "Refine selection/sentence (⌥⇧R) or SayKey live dictation & voice edit (⌥⇧V)."
        }
    }

    private var footerHint: some View {
        HStack(alignment: .top, spacing: 8) {
            SmallDiffMarkView(size: 13)
                .padding(.top, 1.5)
            Text("SmallDiff stays in your menu bar after closing this window. Text is never stored; Proactive checks run on-device only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func appIconThumbnail(size: CGFloat) -> some View {
        if let nsImage = NSImage(named: "BrandIcon") ?? NSApp.applicationIconImage {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            SmallDiffMarkView(size: size * 0.7)
                .frame(width: size, height: size)
        }
    }
}
