import AppKit
import SwiftUI
import SmallDiffCore

enum SmallDiffMainTab: String, CaseIterable, Identifiable {
    case overview
    case playground
    case model

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .playground: return "Try It"
        case .model: return "Model"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "house"
        case .playground: return "text.badge.checkmark"
        case .model: return "cpu"
        }
    }
}

struct SmallDiffMainView: View {
    @Bindable var coordinator: SmallDiffMacCoordinator

    var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
            Divider()

            Group {
                switch coordinator.selectedMainTab {
                case .overview:
                    overviewTab
                case .playground:
                    TryItPlaygroundView(coordinator: coordinator)
                case .model:
                    MacSettingsView(
                        configManager: coordinator.configManager,
                        onActiveConfigUpdated: { coordinator.handleActiveConfigUpdated() }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 580, height: 540)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                appIconThumbnail(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SmallDiff")
                        .font(.system(size: 14, weight: .semibold))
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
            .frame(width: 260)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var statusDotColor: Color {
        if !coordinator.isAccessibilityTrusted { return .orange }
        return coordinator.isEnabled ? .green : .secondary
    }

    private var overviewTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                heroCard
                accessibilityCard
                activeEngineCard
                quickPreferencesCard
                footerHint
            }
            .padding(20)
        }
    }

    private var heroCard: some View {
        HStack(spacing: 14) {
            appIconThumbnail(size: 56)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("SmallDiff")
                        .font(.title2.bold())
                    Text("v\(coordinator.appVersion)")
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                Text("Select English in any editable field, preview minimal edits, and confirm in place — keeping your meaning and tone intact.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var accessibilityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(accessibilityHeadline, systemImage: accessibilityIcon)
                    .font(.headline)
                    .foregroundStyle(coordinator.isAccessibilityTrusted ? Color.green : Color.orange)
                Spacer()
                if coordinator.isAccessibilityTrusted {
                    Text("Ready")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            Text(accessibilityDetail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !coordinator.isAccessibilityTrusted {
                HStack(spacing: 8) {
                    Button("Request Access") {
                        _ = AccessibilityPermissions.isTrusted(prompt: true)
                        coordinator.refreshAccessibilityTrust()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Open System Settings") {
                        AccessibilityPermissions.openSystemSettings()
                    }
                    .buttonStyle(.bordered)

                    Button("Re-check") {
                        coordinator.refreshAccessibilityTrust()
                    }
                    .buttonStyle(.bordered)
                }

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

                Text("Already toggled ON in System Settings? Ad-hoc beta updates change the code hash, leaving a blue toggle bound to the old build — click “Reset Stale Toggle & Re-add” (or remove SmallDiff with “−” in Accessibility and re-enable).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    coordinator.isAccessibilityTrusted ? Color.green.opacity(0.25) : Color.orange.opacity(0.35),
                    lineWidth: 1
                )
        )
    }

    private var accessibilityHeadline: String {
        switch coordinator.trustStatus {
        case .trusted:
            return "Accessibility Access Granted"
        case .untrusted:
            return "Step 1: Enable Accessibility Access"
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
            return "SmallDiff detects selections in editable fields (TextEdit, Chrome textareas, Notes, Slack) and strictly ignores password fields."
        case .untrusted:
            return "Required so SmallDiff can read only your selected text when you click Refine and replace it after you confirm. Password fields are always ignored."
        case .staleAfterUpdate:
            return "macOS cached an older beta signature. Open System Settings → Privacy & Security → Accessibility, toggle SmallDiff off and back on, then click Re-check."
        }
    }

    private var activeEngineCard: some View {
        HStack(spacing: 12) {
            Image(systemName: coordinator.activeConfig.provider == .appleOnDevice ? "sparkles" : "cpu")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color(red: 0.14, green: 0.76, blue: 0.56))
                .frame(width: 34, height: 34)
                .background(Color(red: 0.14, green: 0.76, blue: 0.56).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Active Model")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !coordinator.activeConfig.provider.requiresNetworkEndpoint || coordinator.isActiveEndpointLocal {
                        Text("On-Device")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color(red: 0.14, green: 0.76, blue: 0.56).opacity(0.16), in: Capsule())
                            .foregroundStyle(Color(red: 0.10, green: 0.66, blue: 0.48))
                    }
                }
                Text(coordinator.shortActiveModelLabel)
                    .font(.headline)
                Text(coordinator.activeConfig.displayDestination)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Try It") {
                coordinator.selectedMainTab = .playground
            }
            .buttonStyle(.borderedProminent)

            Button("Change…") {
                coordinator.selectedMainTab = .model
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var quickPreferencesCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enable Selection Refine")
                        .font(.subheadline.weight(.medium))
                    Text("Show the floating Refine pill whenever you select editable English text.")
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch at Login")
                        .font(.subheadline.weight(.medium))
                    Text("Start SmallDiff automatically in your menu bar when you sign in.")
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keyboard Shortcut")
                        .font(.subheadline.weight(.medium))
                    Text("Trigger Refine directly from any app; Enter replaces, Esc cancels, ⌘Z undoes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("⌥ ⇧ R")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var footerHint: some View {
        HStack(alignment: .top, spacing: 8) {
            SmallDiffMarkView(size: 14)
                .padding(.top, 1)
            Text("SmallDiff runs quietly in your menu bar even after closing this window. If macOS hides menu bar icons behind the notch, launch SmallDiff from Spotlight or Applications anytime.")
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
