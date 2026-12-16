import Foundation
import SmallDiffCore

public enum SharedAppGroup {
    /// Resolves `SmallDiffAppGroupID` from Info.plist (configured via `SMALLDIFF_APP_GROUP_ID`
    /// when archiving for a custom Apple Developer Team / TestFlight bundle prefix), falling back
    /// to `SmallDiffStorageKeys.sharedAppGroupID` for local & simulator builds.
    public static func resolve(bundle: Bundle = .main) -> String {
        if let configured = bundle.object(forInfoDictionaryKey: "SmallDiffAppGroupID") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("$(") {
                return trimmed
            }
        }
        return SmallDiffStorageKeys.sharedAppGroupID
    }
}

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
