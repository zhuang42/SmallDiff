import Foundation

public enum SharedKeychainAccessGroup {
    public static let suffix = "com.smalldiff.shared"

    /// Resolves `$(AppIdentifierPrefix)com.smalldiff.shared` from Info.plist when signed with a team.
    /// Returns `nil` for unsigned CI / Simulator builds so Keychain falls back to the target's default group
    /// without throwing `errSecMissingEntitlement (-34018)`.
    public static func resolve(bundle: Bundle = .main) -> String? {
        guard let prefix = bundle.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String else {
            return nil
        }
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else {
            return nil
        }
        return "\(trimmed)\(suffix)"
    }
}
