import AppKit
import Observation
import SwiftUI
import SmallDiffCore

private final class MainWindowDelegate: NSObject, NSWindowDelegate {
    let onClose: @MainActor () -> Void

    init(onClose: @escaping @MainActor () -> Void) {
        self.onClose = onClose
    }

    func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            onClose()
        }
    }
}

@MainActor
@Observable
final class SmallDiffMacCoordinator {
    static let shared = SmallDiffMacCoordinator()

    let configManager: ServiceConfigManager
    let voiceConfigManager: VoiceConfigManager
    let voiceRecorder: MacVoiceRecorder
    let sessionController: RefineSessionController
    let proactiveController: ProactiveSuggestionController
    let selectionMonitor: AXSelectionMonitor
    let panelController: FloatingPanelController
    private let refineClient: MacHybridRefineClient

    var trustStatus: AccessibilityTrustStatus = .untrusted
    var isAccessibilityTrusted: Bool {
        trustStatus.isUsable
    }

    var isEnabled: Bool = true {
        didSet {
            if isEnabled && isAccessibilityTrusted {
                panelController.start()
            } else {
                panelController.stop()
            }
            onStatusChanged?()
        }
    }

    var activeConfig: ServiceConfig
    var activeVoiceConfig: VoiceServiceConfig
    var launchAtLogin: Bool = LoginItemManager.isEnabled
    var selectedMainTab: SmallDiffMainTab = .general
    var isTryItPresented: Bool = false

    var onStatusChanged: (() -> Void)?

    private var trustPollTimer: Timer?
    private var accessibilityNotificationObserver: NSObjectProtocol?
    private var mainWindow: NSWindow?
    private var mainWindowDelegate: MainWindowDelegate?
    private var hotkeyManager: GlobalHotkeyManager?

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.6"
    }

    var menuStatusHeadline: String {
        if !isAccessibilityTrusted {
            return trustStatus == .staleAfterUpdate ? "Refresh Accessibility" : "Accessibility Needed"
        }
        return isEnabled ? "Ready" : "Paused"
    }

    var shortActiveModelLabel: String {
        switch activeConfig.provider {
        case .appleOnDevice:
            return "Apple Intelligence (On-Device)"
        case .ollama:
            return "\(activeConfig.modelName) (Ollama)"
        case .openAICompatible:
            return activeConfig.modelName
        }
    }

    var isActiveEndpointLocal: Bool {
        activeConfig.supportsOnDeviceProactive
    }

    init() {
        let storage = UserDefaultsConfigStorage()
        let secrets = KeychainSecretStore()
        let client = MacHybridRefineClient()
        let preferredDefault = MacHybridRefineClient.preferredOnDeviceDefaultConfig()
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: preferredDefault,
            client: client
        )
        let voiceManager = VoiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault
        )
        let voiceRecorder = MacVoiceRecorder(voiceConfigManager: voiceManager)
        let session = RefineSessionController(client: client, configManager: configManager)
        let proactive = ProactiveSuggestionController(client: client, configManager: configManager)
        let monitor = AXSelectionMonitor()
        var openVoiceSettingsClosure: () -> Void = {}
        let panels = FloatingPanelController(
            session: session,
            proactiveController: proactive,
            monitor: monitor,
            voiceConfigManager: voiceManager,
            voiceRecorder: voiceRecorder,
            activeModelLabelProvider: {
                let cfg = configManager.activeConfig
                return cfg.provider == .appleOnDevice ? "On-Device" : cfg.modelName
            },
            isProactiveEnabledProvider: {
                let cfg = configManager.activeConfig
                return cfg.proactiveEnabled && cfg.supportsOnDeviceProactive
            },
            onOpenVoiceSettings: {
                openVoiceSettingsClosure()
            }
        )

        self.refineClient = client
        self.configManager = configManager
        self.voiceConfigManager = voiceManager
        self.voiceRecorder = voiceRecorder
        self.sessionController = session
        self.proactiveController = proactive
        self.selectionMonitor = monitor
        self.panelController = panels
        self.activeConfig = configManager.activeConfig
        self.activeVoiceConfig = voiceManager.activeConfig

        openVoiceSettingsClosure = { [weak self] in
            Task { @MainActor [weak self] in
                self?.showMainWindow(tab: .voice)
            }
        }

        configManager.onConfigChanged = { [weak self] updated in
            Task { @MainActor [weak self] in
                self?.activeConfig = updated
                self?.panelController.notifyProactivePreferenceChanged()
                self?.onStatusChanged?()
                if updated.provider == .appleOnDevice {
                    MacHybridRefineClient.prewarmIfAvailable(style: updated.defaultStyle)
                }
            }
        }
        voiceManager.onConfigChanged = { [weak self] updated in
            Task { @MainActor [weak self] in
                self?.activeVoiceConfig = updated
                self?.onStatusChanged?()
            }
        }

        refreshAccessibilityTrust()
        startTrustPollingIfNeeded()
    }

    func startInteractiveServices() {
        ProcessInfo.processInfo.disableAutomaticTermination("SmallDiff menu bar assistant")

        if activeConfig.provider == .appleOnDevice {
            MacHybridRefineClient.prewarmIfAvailable(style: activeConfig.defaultStyle)
        }

        if hotkeyManager == nil {
            let manager = GlobalHotkeyManager(
                voiceTriggerMode: .holdRightOption,
                onTrigger: { [weak self] in
                    self?.triggerManualRefine()
                },
                onVoiceTrigger: { [weak self] in
                    self?.triggerManualVoice()
                },
                onVoicePushToTalkStart: { [weak self] in
                    self?.triggerPushToTalkStart()
                },
                onVoicePushToTalkFinish: { [weak self] tooShort in
                    self?.triggerPushToTalkFinish(tooShort: tooShort)
                },
                onVoicePushToTalkCancel: { [weak self] in
                    self?.panelController.cancelVoiceTurnFromPushToTalk()
                }
            )
            manager.register()
            hotkeyManager = manager
        }

        if accessibilityNotificationObserver == nil {
            accessibilityNotificationObserver = DistributedNotificationCenter.default().addObserver(
                forName: AccessibilityPermissions.systemAccessibilityChangedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshAccessibilityTrust()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self?.refreshAccessibilityTrust()
                }
            }
        }

        refreshAccessibilityTrust()
    }

    func shutdown() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        if let observer = accessibilityNotificationObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            accessibilityNotificationObserver = nil
        }
        hotkeyManager?.unregister()
        hotkeyManager = nil
        voiceRecorder.cancel()
        panelController.stop()
    }

    func handleActiveConfigUpdated() {
        configManager.reloadFromStorage()
        activeConfig = configManager.activeConfig
        panelController.notifyProactivePreferenceChanged()
        onStatusChanged?()
    }

    func handleVoiceConfigUpdated() {
        voiceConfigManager.reloadFromStorage()
        activeVoiceConfig = voiceConfigManager.activeConfig
        onStatusChanged?()
    }

    func setDefaultStyle(_ style: RefineStyle) {
        configManager.updateDefaultStyle(style)
        activeConfig = configManager.activeConfig
        onStatusChanged?()
    }

    func setProactiveEnabled(_ enabled: Bool) {
        let allowed = enabled && activeConfig.supportsOnDeviceProactive
        configManager.updateProactiveEnabled(allowed)
        activeConfig = configManager.activeConfig
        panelController.notifyProactivePreferenceChanged()
        onStatusChanged?()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        _ = LoginItemManager.setEnabled(enabled)
        launchAtLogin = LoginItemManager.isEnabled
        onStatusChanged?()
    }

    func triggerManualRefine() {
        guard isAccessibilityTrusted && isEnabled else {
            showMainWindow(tab: .general)
            return
        }
        panelController.triggerRefineFromHotkey()
    }

    func triggerManualVoice() {
        guard isAccessibilityTrusted else {
            showMainWindow(tab: .general)
            return
        }
        panelController.triggerVoiceFromHotkey()
    }

    func triggerPushToTalkStart() {
        if !isAccessibilityTrusted {
            refreshAccessibilityTrust()
        }
        guard isAccessibilityTrusted else {
            showMainWindow(tab: .general)
            return
        }
        panelController.triggerVoicePushToTalkStart()
    }

    func triggerPushToTalkFinish(tooShort: Bool) {
        panelController.triggerVoicePushToTalkFinish(tooShort: tooShort)
    }

    func refineTextDirectly(_ text: String, style: RefineStyle? = nil) async throws -> RefineOutcome {
        configManager.reloadFromStorage()
        let cfg = configManager.activeConfig
        let key = configManager.effectiveAPIKey(for: cfg)
        return try await refineClient.refine(
            selectedText: text,
            style: style ?? cfg.defaultStyle,
            config: cfg,
            apiKey: key
        )
    }

    func showTryItPlayground() {
        showMainWindow(tab: .refine)
        isTryItPresented = true
    }

    func showMainWindow(tab: SmallDiffMainTab = .general) {
        selectedMainTab = tab
        launchAtLogin = LoginItemManager.isEnabled
        refreshAccessibilityTrust()

        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }

        if let existing = mainWindow {
            bringWindowToFront(existing)
            return
        }

        let rootView = SmallDiffMainView(coordinator: self)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 468),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SmallDiff"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.contentView = NSHostingView(rootView: rootView)
        window.center()
        window.isReleasedWhenClosed = false

        let windowDelegate = MainWindowDelegate { [weak self] in
            self?.handleMainWindowClosed()
        }
        window.delegate = windowDelegate
        mainWindowDelegate = windowDelegate
        mainWindow = window

        bringWindowToFront(window)
    }

    func showAboutPanel() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "SmallDiff",
            .applicationVersion: appVersion,
            .credits: NSAttributedString(
                string: "Minimal inline English refinement.\nPrivacy-first: never saves your text.",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
        ])
    }

    func refreshAccessibilityTrust() {
        let status = AccessibilityPermissions.currentStatus(prompt: false)
        let changed = status != trustStatus
        trustStatus = status
        let tapActive: Bool
        if status.isUsable {
            tapActive = hotkeyManager?.ensurePushToTalkTapActive() ?? true
            if isEnabled {
                panelController.start()
            } else {
                panelController.stop()
            }
        } else {
            hotkeyManager?.stopPushToTalkTap()
            panelController.stop()
            tapActive = false
        }

        if status.isUsable && tapActive {
            trustPollTimer?.invalidate()
            trustPollTimer = nil
        } else {
            startTrustPollingIfNeeded()
        }

        if changed {
            onStatusChanged?()
        }
    }

    private func handleMainWindowClosed() {
        // Keep SmallDiff running silently in the menu bar and remove the Dock icon once the window closes.
        let hasVisibleMain = mainWindow?.isVisible == true
        if !hasVisibleMain {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Private

    private func bringWindowToFront(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        // Brief level bump ensures first-launch window reliably clears Terminal/Finder on macOS 15–26.
        window.level = .floating
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            window.level = .normal
        }
    }

    private func startTrustPollingIfNeeded() {
        let needsPushToTalkTap = hotkeyManager != nil && !(hotkeyManager?.isPushToTalkTapActive ?? false)
        guard (!isAccessibilityTrusted || needsPushToTalkTap), trustPollTimer == nil else { return }
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAccessibilityTrust()
            }
        }
    }
}

@MainActor
final class SmallDiffMacAppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static var isSmokeTest: Bool {
        ProcessInfo.processInfo.arguments.contains("--smoke-test")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = SmallDiffMacCoordinator.shared
        installMainMenu()

        // Always install the AppKit NSStatusItem so menu bar presence is guaranteed across macOS 14–26.
        let statusBar = StatusBarController(coordinator: coordinator)
        self.statusBarController = statusBar
        coordinator.onStatusChanged = { [weak statusBar] in
            statusBar?.refreshAppearance()
            statusBar?.rebuildMenu()
        }

        if Self.isSmokeTest {
            let ready = statusBar.isStatusItemReady
            let provider = coordinator.activeConfig.provider.rawValue
            let model = coordinator.activeConfig.modelName
            let hasIcon = NSApp.applicationIconImage != nil
            let version = coordinator.appVersion
            let proactiveEnabled = coordinator.activeConfig.proactiveEnabled
            print("SMOKE_TEST_RESULT statusItemReady=\(ready) hasAppIcon=\(hasIcon) version=\(version) proactiveEnabled=\(proactiveEnabled) provider=\(provider) model=\(model)")
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                exit(ready ? 0 : 1)
            }
            return
        }

        guard !Self.isRunningUnitTests else {
            return
        }

        coordinator.startInteractiveServices()

        // Present the Control Center window on launch when Accessibility is not yet granted
        // or on first run so the user immediately sees SmallDiff (even behind a MacBook notch).
        let hasCompletedWelcomeKey = "smalldiff.mac.hasShownWelcome.v1"
        let hasShownWelcome = UserDefaults.standard.bool(forKey: hasCompletedWelcomeKey)
        if !coordinator.isAccessibilityTrusted || !hasShownWelcome {
            UserDefaults.standard.set(true, forKey: hasCompletedWelcomeKey)
            coordinator.showMainWindow(tab: .general)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Self.isRunningUnitTests else { return false }
        SmallDiffMacCoordinator.shared.showMainWindow(tab: .general)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        SmallDiffMacCoordinator.shared.shutdown()
    }

    private func installMainMenu() {
        let mainMenu = NSMenu(title: "MainMenu")

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "SmallDiff")
        let aboutItem = NSMenuItem(title: "About SmallDiff", action: #selector(handleMainMenuAbout), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        let prefsItem = NSMenuItem(title: "Settings…", action: #selector(handleMainMenuSettings), keyEquivalent: ",")
        prefsItem.target = self
        appMenu.addItem(prefsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide SmallDiff", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit SmallDiff", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (enables Cmd+C/V/X/A/Z in Settings & Playground TextEditors)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu (enables Cmd+W / Cmd+M)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleMainMenuAbout() {
        SmallDiffMacCoordinator.shared.showAboutPanel()
    }

    @objc private func handleMainMenuSettings() {
        SmallDiffMacCoordinator.shared.showMainWindow(tab: .general)
    }
}

@main
enum SmallDiffMacMain {
    @MainActor private static var retainedDelegate: SmallDiffMacAppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = SmallDiffMacAppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
