import AppKit
import Observation
import SwiftUI
import SmallDiffCore

@MainActor
@Observable
final class SmallDiffMacCoordinator {
    static let shared = SmallDiffMacCoordinator()

    let configManager: ServiceConfigManager
    let sessionController: RefineSessionController
    let selectionMonitor: AXSelectionMonitor
    let panelController: FloatingPanelController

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
        }
    }

    private var trustPollTimer: Timer?
    private var onboardingWindow: NSWindow?

    init() {
        let storage = UserDefaultsConfigStorage()
        let secrets = KeychainSecretStore()
        let client = MacHybridRefineClient()
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault,
            client: client
        )
        let session = RefineSessionController(client: client, configManager: configManager)
        let monitor = AXSelectionMonitor()
        let panels = FloatingPanelController(session: session, monitor: monitor)

        self.configManager = configManager
        self.sessionController = session
        self.selectionMonitor = monitor
        self.panelController = panels

        refreshAccessibilityTrust()
        startTrustPollingIfNeeded()
    }

    func presentOnboardingIfNeededOnLaunch() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        ProcessInfo.processInfo.disableAutomaticTermination("SmallDiff menu bar assistant")
        guard !isAccessibilityTrusted else { return }
        showOnboardingWindow()
    }

    func showOnboardingWindow() {
        if let existing = onboardingWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let view = MacOnboardingView(
            isAccessibilityTrusted: Binding(
                get: { self.isAccessibilityTrusted },
                set: { _ in self.refreshAccessibilityTrust() }
            ),
            onRefreshTrust: { [weak self] in
                self?.refreshAccessibilityTrust()
            },
            onFinish: { [weak self] in
                self?.onboardingWindow?.close()
                self?.onboardingWindow = nil
            }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 290),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to SmallDiff"
        window.contentView = NSHostingView(rootView: view)
        window.center()
        window.isReleasedWhenClosed = false
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        onboardingWindow = window
    }

    func refreshAccessibilityTrust() {
        let status = AccessibilityPermissions.currentStatus(prompt: false)
        trustStatus = status
        if status.isUsable && isEnabled {
            panelController.start()
            trustPollTimer?.invalidate()
            trustPollTimer = nil
        } else {
            panelController.stop()
        }
    }

    private func startTrustPollingIfNeeded() {
        guard !isAccessibilityTrusted else { return }
        trustPollTimer?.invalidate()
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAccessibilityTrust()
            }
        }
    }
}

@MainActor
final class SmallDiffMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        SmallDiffMacCoordinator.shared.presentOnboardingIfNeededOnLaunch()
    }
}

@main
struct SmallDiffMacApp: App {
    @NSApplicationDelegateAdaptor(SmallDiffMacAppDelegate.self) private var appDelegate
    @State private var coordinator = SmallDiffMacCoordinator.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text("SmallDiff")
                    .font(.headline)

                Text(statusCaption)
                    .font(.caption)
                    .foregroundStyle(coordinator.isAccessibilityTrusted ? Color.secondary : Color.orange)

                Divider()

                Toggle("Enable Selection Refine", isOn: $coordinator.isEnabled)

                if !coordinator.isAccessibilityTrusted {
                    Button(coordinator.trustStatus == .staleAfterUpdate ? "Refresh Accessibility Permission…" : "Grant Accessibility Permission…") {
                        coordinator.showOnboardingWindow()
                    }
                }

                Button("Settings…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "settings")
                }
                .keyboardShortcut(",", modifiers: .command)

                Divider()

                Button("Quit SmallDiff") {
                    coordinator.panelController.stop()
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(8)
        } label: {
            Image(systemName: coordinator.isAccessibilityTrusted ? "sparkles" : "exclamationmark.triangle")
                .accessibilityLabel("SmallDiff")
        }

        Window("SmallDiff Settings", id: "settings") {
            MacSettingsView(configManager: coordinator.configManager)
        }
        .windowResizability(.contentSize)
    }

    private var statusCaption: String {
        switch coordinator.trustStatus {
        case .trusted:
            return "Ready • \(coordinator.configManager.activeConfig.modelName)"
        case .untrusted:
            return "Accessibility Permission Needed"
        case .staleAfterUpdate:
            return "Accessibility Expired — Toggle Off/On & Reopen"
        }
    }
}
