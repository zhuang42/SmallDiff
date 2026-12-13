import AppKit
import ApplicationServices

enum AccessibilityTrustStatus: Equatable {
    case trusted
    case untrusted
    /// On macOS 26, re-signing/updating an ad-hoc beta can leave `AXIsProcessTrusted()` returning `true`
    /// while live AX queries fail with `.apiDisabled` until the user toggles Accessibility off/on and reopens.
    case staleAfterUpdate

    var isUsable: Bool {
        self == .trusted
    }
}

enum AccessibilityPermissions {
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
}
