import AppKit
import ApplicationServices

enum AccessibilityTrustStatus: Equatable {
    case trusted
    case untrusted
    /// On macOS 26, re-signing/updating an ad-hoc beta can leave `AXIsProcessTrusted()` returning `true`
    /// while live AX queries fail with `.apiDisabled` until the user removes/re-adds Accessibility and reopens.
    case staleAfterUpdate

    var isUsable: Bool {
        self == .trusted
    }
}

enum AccessibilityPermissions {
    static let systemAccessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")

    static func isTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Performs a live Accessibility probe to catch stale macOS 26 TCC caches after beta updates.
    static func currentStatus(prompt: Bool = false) -> AccessibilityTrustStatus {
        guard isTrusted(prompt: prompt) else {
            return .untrusted
        }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        var focusedApp: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedApplicationAttribute as CFString,
            &focusedApp
        )
        if status == .apiDisabled {
            return .staleAfterUpdate
        }
        return .trusted
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Clears only SmallDiff's stale TCC Accessibility entry (caused when an ad-hoc beta binary is replaced
    /// and macOS keeps a blue toggle bound to the previous build's cdhash), then prompts fresh registration.
    static func resetStaleGrantAndPrompt() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.smalldiff.mac"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        try? process.run()
        process.waitUntilExit()

        _ = isTrusted(prompt: true)
        openSystemSettings()
    }

    /// Cleanly relaunches SmallDiff from its own bundle path so macOS picks up newly granted Accessibility rights.
    static func relaunchCurrentApp() {
        let bundleURL = Bundle.main.bundleURL
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", bundleURL.path]
        try? process.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.terminate(nil)
        }
    }
}
