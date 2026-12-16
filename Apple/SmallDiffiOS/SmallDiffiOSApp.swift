import SwiftUI
import SmallDiffCore

enum SmallDiffiOSTab: Hashable {
    case sayKey
    case setup
    case models
}

struct ContentView: View {
    let configManager: ServiceConfigManager
    let voiceConfigManager: VoiceConfigManager

    @State private var selectedTab: SmallDiffiOSTab = .sayKey
    @State private var autoStartDictationSignal: UUID?

    var body: some View {
        TabView(selection: $selectedTab) {
            VoiceDraftView(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: configManager,
                autoStartSignal: $autoStartDictationSignal
            )
            .tabItem {
                Label("SayKey", systemImage: "waveform")
            }
            .tag(SmallDiffiOSTab.sayKey)

            KeyboardSetupGuideView()
                .tabItem {
                    Label("Setup", systemImage: "keyboard")
                }
                .tag(SmallDiffiOSTab.setup)

            IOSSettingsView(
                configManager: configManager,
                voiceConfigManager: voiceConfigManager
            )
            .tabItem {
                Label("Settings", systemImage: "slider.horizontal.3")
            }
            .tag(SmallDiffiOSTab.models)
        }
        .onOpenURL { url in
            if VoiceHandoffBridge.isDictateURL(url) {
                selectedTab = .sayKey
                autoStartDictationSignal = UUID()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .smallDiffStartDictation)) { _ in
            selectedTab = .sayKey
            autoStartDictationSignal = UUID()
        }
    }
}

@main
struct SmallDiffiOSApp: App {
    private let configManager: ServiceConfigManager
    private let voiceConfigManager: VoiceConfigManager

    init() {
        let storage = UserDefaultsConfigStorage(suiteName: SharedAppGroup.resolve())
        let secrets = KeychainSecretStore(accessGroup: SharedKeychainAccessGroup.resolve())
        self.configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            client: LLMClient()
        )
        self.voiceConfigManager = VoiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            connectionTester: GeminiVoiceConnectionTester()
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                configManager: configManager,
                voiceConfigManager: voiceConfigManager
            )
        }
    }
}
