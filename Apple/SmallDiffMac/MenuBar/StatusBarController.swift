import AppKit
import SmallDiffCore

/// Owns the macOS menu bar `NSStatusItem` and native `NSMenu`.
/// Using AppKit `NSStatusItem` directly avoids SwiftUI `MenuBarExtra` layout/lifecycle quirks
/// on macOS 14–26 and guarantees a crisp vector template icon with explicit visibility control.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let coordinator: SmallDiffMacCoordinator
    private let statusItem: NSStatusItem
    private let menu: NSMenu

    init(coordinator: SmallDiffMacCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu(title: "SmallDiff")
        super.init()

        statusItem.autosaveName = "com.smalldiff.mac.statusitem"
        statusItem.behavior = []
        statusItem.isVisible = true
        menu.delegate = self
        statusItem.menu = menu

        refreshAppearance()
        rebuildMenu()
    }

    var isStatusItemReady: Bool {
        statusItem.isVisible && statusItem.button?.image != nil
    }

    func refreshAppearance() {
        guard let button = statusItem.button else { return }

        let visualState: SmallDiffMenuBarIcon.VisualState
        if !coordinator.isAccessibilityTrusted {
            visualState = .needsPermission
        } else if !coordinator.isEnabled {
            visualState = .paused
        } else {
            visualState = .ready
        }

        let icon = SmallDiffMenuBarIcon.makeImage(state: visualState)
        button.image = icon
        button.imagePosition = .imageOnly
        button.alphaValue = coordinator.isEnabled ? 1.0 : 0.45
        button.toolTip = "SmallDiff — \(coordinator.menuStatusHeadline) (\(coordinator.shortActiveModelLabel))"
        button.setAccessibilityLabel("SmallDiff")
        statusItem.isVisible = true
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        coordinator.refreshAccessibilityTrust()
        refreshAppearance()
        rebuildMenu()
    }

    func rebuildMenu() {
        menu.removeAllItems()

        // 1. Live Status Header
        let statusItemHeader = NSMenuItem(
            title: "SmallDiff  •  \(coordinator.menuStatusHeadline)",
            action: nil,
            keyEquivalent: ""
        )
        statusItemHeader.isEnabled = false
        menu.addItem(statusItemHeader)

        let modelSubtitle = NSMenuItem(
            title: "Model: \(coordinator.shortActiveModelLabel)",
            action: nil,
            keyEquivalent: ""
        )
        modelSubtitle.isEnabled = false
        menu.addItem(modelSubtitle)

        menu.addItem(.separator())

        // 2. Primary Actions
        let refineNowItem = NSMenuItem(
            title: "Refine Selection Now",
            action: #selector(handleRefineNow),
            keyEquivalent: "r"
        )
        refineNowItem.keyEquivalentModifierMask = [.option, .shift]
        refineNowItem.target = self
        refineNowItem.isEnabled = coordinator.isAccessibilityTrusted && coordinator.isEnabled
        menu.addItem(refineNowItem)

        let voiceTitle: String
        switch coordinator.activeVoiceConfig.triggerMode {
        case .holdRightOption:
            voiceTitle = "SayKey Voice Dictate (Hold Right ⌥)"
        case .holdFn:
            voiceTitle = "SayKey Voice Dictate (Hold Fn)"
        case .toggleShortcutOnly:
            voiceTitle = "SayKey Voice Dictate / Edit"
        }
        let voiceNowItem = NSMenuItem(
            title: voiceTitle,
            action: #selector(handleVoiceNow),
            keyEquivalent: "v"
        )
        voiceNowItem.keyEquivalentModifierMask = [.option, .shift]
        voiceNowItem.target = self
        voiceNowItem.isEnabled = coordinator.isAccessibilityTrusted
        menu.addItem(voiceNowItem)

        let toggleItem = NSMenuItem(
            title: "Enable Selection Refine",
            action: #selector(handleToggleEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = coordinator.isEnabled ? .on : .off
        menu.addItem(toggleItem)

        let proactiveItem = NSMenuItem(
            title: coordinator.activeConfig.supportsOnDeviceProactive
                ? "Proactive Suggestions (On-Device)"
                : "Proactive Suggestions (Requires On-Device Model)",
            action: #selector(handleToggleProactive),
            keyEquivalent: ""
        )
        proactiveItem.target = self
        proactiveItem.state = (coordinator.activeConfig.proactiveEnabled && coordinator.activeConfig.supportsOnDeviceProactive) ? .on : .off
        proactiveItem.isEnabled = coordinator.activeConfig.supportsOnDeviceProactive && coordinator.isEnabled
        menu.addItem(proactiveItem)

        let styleParent = NSMenuItem(
            title: "Default Style: \(coordinator.activeConfig.defaultStyle.displayName)",
            action: nil,
            keyEquivalent: ""
        )
        let styleSubmenu = NSMenu(title: "Default Style")
        let minimalItem = NSMenuItem(
            title: "Minimal (Grammar & Spelling)",
            action: #selector(handleSelectMinimalStyle),
            keyEquivalent: ""
        )
        minimalItem.target = self
        minimalItem.state = coordinator.activeConfig.defaultStyle == .minimal ? .on : .off
        styleSubmenu.addItem(minimalItem)

        let nativeItem = NSMenuItem(
            title: "Native (Natural Local English)",
            action: #selector(handleSelectNativeStyle),
            keyEquivalent: ""
        )
        nativeItem.target = self
        nativeItem.state = coordinator.activeConfig.defaultStyle == .native ? .on : .off
        styleSubmenu.addItem(nativeItem)
        styleParent.submenu = styleSubmenu
        menu.addItem(styleParent)

        if !coordinator.isAccessibilityTrusted {
            let permTitle = coordinator.trustStatus == .staleAfterUpdate
                ? "Refresh Accessibility Permission…"
                : "Grant Accessibility Permission…"
            let permItem = NSMenuItem(
                title: permTitle,
                action: #selector(handleOpenSetup),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        // 3. Control Center Tabs
        let openHomeItem = NSMenuItem(
            title: "Open SmallDiff…",
            action: #selector(handleOpenHome),
            keyEquivalent: ""
        )
        openHomeItem.target = self
        menu.addItem(openHomeItem)

        let voiceSettingsItem = NSMenuItem(
            title: "SayKey Voice Settings…",
            action: #selector(handleOpenVoiceSettings),
            keyEquivalent: ""
        )
        voiceSettingsItem.target = self
        menu.addItem(voiceSettingsItem)

        let tryItItem = NSMenuItem(
            title: "Try It Playground…",
            action: #selector(handleOpenPlayground),
            keyEquivalent: ""
        )
        tryItItem.target = self
        menu.addItem(tryItItem)

        let settingsItem = NSMenuItem(
            title: "Model Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        // 4. Launch at Login & App Info
        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(handleToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = LoginItemManager.isEnabled ? .on : .off
        menu.addItem(loginItem)

        let aboutItem = NSMenuItem(
            title: "About SmallDiff",
            action: #selector(handleAbout),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit SmallDiff",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func handleRefineNow() {
        coordinator.triggerManualRefine()
    }

    @objc private func handleVoiceNow() {
        coordinator.triggerManualVoice()
    }

    @objc private func handleToggleEnabled() {
        coordinator.isEnabled.toggle()
        refreshAppearance()
    }

    @objc private func handleToggleProactive() {
        coordinator.setProactiveEnabled(!coordinator.activeConfig.proactiveEnabled)
        rebuildMenu()
    }

    @objc private func handleSelectMinimalStyle() {
        coordinator.setDefaultStyle(.minimal)
        rebuildMenu()
    }

    @objc private func handleSelectNativeStyle() {
        coordinator.setDefaultStyle(.native)
        rebuildMenu()
    }

    @objc private func handleOpenSetup() {
        coordinator.showMainWindow(tab: .overview)
    }

    @objc private func handleOpenHome() {
        coordinator.showMainWindow(tab: .overview)
    }

    @objc private func handleOpenVoiceSettings() {
        coordinator.showMainWindow(tab: .voice)
    }

    @objc private func handleOpenPlayground() {
        coordinator.showMainWindow(tab: .playground)
    }

    @objc private func handleOpenSettings() {
        coordinator.showMainWindow(tab: .model)
    }

    @objc private func handleToggleLaunchAtLogin() {
        let next = !LoginItemManager.isEnabled
        _ = LoginItemManager.setEnabled(next)
        coordinator.launchAtLogin = LoginItemManager.isEnabled
    }

    @objc private func handleAbout() {
        coordinator.showAboutPanel()
    }

    @objc private func handleQuit() {
        coordinator.shutdown()
        NSApp.terminate(nil)
    }
}
