import AppKit
import SwiftUI
import SmallDiffCore

enum SmallDiffMainTab: String, CaseIterable, Identifiable {
    case general
    case voice
    case refine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .voice: return "Voice"
        case .refine: return "Refine"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .voice: return "waveform"
        case .refine: return "text.badge.checkmark"
        }
    }
}

struct SmallDiffMainView: View {
    @Bindable var coordinator: SmallDiffMacCoordinator
    @State private var showTroubleshooting = false

    var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
            Divider()

            Group {
                switch coordinator.selectedMainTab {
                case .general:
                    generalTab
                case .voice:
                    MacVoiceSettingsView(
                        voiceConfigManager: coordinator.voiceConfigManager,
                        refineConfigManager: coordinator.configManager,
                        onVoiceConfigUpdated: { coordinator.handleVoiceConfigUpdated() }
                    )
                case .refine:
                    MacSettingsView(
                        configManager: coordinator.configManager,
                        voiceConfigManager: coordinator.voiceConfigManager,
                        defaultStyle: Binding(
                            get: { coordinator.activeConfig.defaultStyle },
                            set: { coordinator.setDefaultStyle($0) }
                        ),
                        onOpenTryIt: { coordinator.showTryItPlayground() },
                        onActiveConfigUpdated: { coordinator.handleActiveConfigUpdated() }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 540, height: 468)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $coordinator.isTryItPresented) {
            VStack(spacing: 0) {
                HStack {
                    Text("Try It Playground")
                        .font(.headline)
                    Spacer()
                    Button("Done") {
                        coordinator.isTryItPresented = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
                .padding(.vertical, 10)
                .background(.bar)
                Divider()
                TryItPlaygroundView(coordinator: coordinator)
            }
            .frame(width: 560, height: 520)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    // MARK: - Top Navigation Bar (3 Focused Tabs)

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                appIconThumbnail(size: 30)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text("SmallDiff")
                            .font(.system(size: 13.5, weight: .semibold))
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
                            .frame(width: 6.5, height: 6.5)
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
            .frame(width: 252)
        }
        .padding(.horizontal, SmallDiffTokens.Spacing.pagePadding)
        .padding(.vertical, 11)
        .background(.bar)
    }

    private var statusDotColor: Color {
        if !coordinator.isAccessibilityTrusted { return .orange }
        return coordinator.isEnabled ? .green : .secondary
    }

    // MARK: - General Tab (Distilled: Shortcuts + Behavior + Conditional Permission Alert)

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !coordinator.isAccessibilityTrusted {
                    accessibilityAlertCard
                }

                shortcutsCard
                behaviorCard

                Text("Runs in your menu bar · never stores your text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)
            }
            .padding(SmallDiffTokens.Spacing.pagePadding)
        }
    }

    private var accessibilityAlertCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: coordinator.trustStatus == .staleAfterUpdate
                      ? "arrow.triangle.2.circlepath.circle.fill"
                      : "hand.raised.circle.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text(coordinator.trustStatus == .staleAfterUpdate
                         ? "Refresh Accessibility After Update"
                         : "Accessibility Access Needed")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(coordinator.trustStatus == .staleAfterUpdate
                         ? "Re-toggle SmallDiff in Privacy & Security → Accessibility."
                         : "Required to read selected text on Refine and insert voice dictation.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                if coordinator.trustStatus == .staleAfterUpdate {
                    Button("Open System Settings") {
                        AccessibilityPermissions.openSystemSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button("Enable Accessibility") {
                        _ = AccessibilityPermissions.isTrusted(prompt: true)
                        coordinator.refreshAccessibilityTrust()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("Open System Settings") {
                        AccessibilityPermissions.openSystemSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Re-check") {
                    coordinator.refreshAccessibilityTrust()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            DisclosureGroup("Already enabled in System Settings?", isExpanded: $showTroubleshooting) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ad-hoc beta updates can leave a stale toggle in System Settings:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                .padding(.top, 4)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.38), lineWidth: 1)
        )
    }

    private var voiceTriggerHint: String {
        switch coordinator.activeVoiceConfig.triggerMode {
        case .holdRightOption:
            return "Hold to speak, release to insert"
        case .holdFn:
            return "Hold Fn to speak, release to insert"
        case .toggleShortcutOnly:
            return "Press to start and stop dictation"
        }
    }

    private var shortcutsCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Voice Dictation")
                        .font(.subheadline.weight(.medium))
                    Text(voiceTriggerHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Picker("", selection: Binding(
                    get: { coordinator.activeVoiceConfig.triggerMode },
                    set: { coordinator.setVoiceTriggerMode($0) }
                )) {
                    ForEach(VoiceTriggerMode.allCases) { mode in
                        Text(mode.shortKeyLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
            }

            Divider()

            HStack {
                Text("Refine Selection")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("⌥ ⇧ R")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Color.secondary.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control - 1, style: .continuous)
                    )
            }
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

    private var behaviorCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Selection Refine Pill")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Toggle("", isOn: $coordinator.isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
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
                    if !coordinator.isActiveEndpointLocal {
                        Text("Requires an on-device Refine model.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
                Text("Launch at Login")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { coordinator.launchAtLogin },
                    set: { coordinator.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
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

    @ViewBuilder
    private func appIconThumbnail(size: CGFloat) -> some View {
        if let appIcon = NSApp.applicationIconImage {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            Image(systemName: "text.badge.checkmark")
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
                .background(
                    Color.accentColor.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                )
        }
    }
}
