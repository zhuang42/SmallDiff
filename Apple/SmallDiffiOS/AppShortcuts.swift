import AppIntents
import Foundation

/// Exposes SayKey bilingual voice dictation to iPhone Action Button, Control Center,
/// Lock Screen, Back Tap, and Siri Shortcuts.
struct StartSayKeyDictationIntent: AppIntent {
    static var title: LocalizedStringResource = "Start SayKey Voice Dictation"
    static var description = IntentDescription("Opens SmallDiff SayKey and immediately starts bilingual Chinese + English voice input.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .smallDiffStartDictation, object: nil)
        return .result()
    }
}

struct SmallDiffAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSayKeyDictationIntent(),
            phrases: [
                "Start dictation in \(.applicationName)",
                "Speak with \(.applicationName)"
            ],
            shortTitle: "SayKey Voice",
            systemImageName: "waveform"
        )
    }
}
