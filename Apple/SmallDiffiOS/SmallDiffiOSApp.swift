import SwiftUI
import SmallDiffCore

struct ContentView: View {
    let configManager: ServiceConfigManager

    var body: some View {
        TabView {
            KeyboardSetupGuideView()
                .tabItem {
                    Label("Setup", systemImage: "keyboard")
                }

            VoiceDraftView()
                .tabItem {
                    Label("SayKey", systemImage: "waveform")
                }

            IOSSettingsView(configManager: configManager)
                .tabItem {
                    Label("Model", systemImage: "slider.horizontal.3")
                }
        }
    }
}

@main
struct SmallDiffiOSApp: App {
    private let configManager: ServiceConfigManager

    init() {
        let storage = UserDefaultsConfigStorage(suiteName: SmallDiffStorageKeys.sharedAppGroupID)
        let secrets = KeychainSecretStore(accessGroup: SharedKeychainAccessGroup.resolve())
        self.configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            client: LLMClient()
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView(configManager: configManager)
        }
    }
}
