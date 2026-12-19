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
    @ObservedObject var dictationHost: SayKeyDictationHost

    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: SmallDiffiOSTab = .sayKey
    @State private var autoStartDictationSignal: UUID?

    var body: some View {
        TabView(selection: $selectedTab) {
            VoiceDraftView(
                voiceConfigManager: voiceConfigManager,
                refineConfigManager: configManager,
                dictationHost: dictationHost,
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
            if SayKeyBridgeURL.isDictateURL(url) {
                selectedTab = .sayKey
                Task {
                    await dictationHost.activate(fromKeyboardLaunch: true)
                }
            } else if SayKeyBridgeURL.isConsentURL(url) {
                selectedTab = .sayKey
                dictationHost.presentCloudConsentIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .smallDiffStartDictation)) { _ in
            selectedTab = .sayKey
            autoStartDictationSignal = UUID()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                dictationHost.renewIdleTimerIfActive()
            }
        }
    }
}

@main
struct SmallDiffiOSApp: App {
    private let configManager: ServiceConfigManager
    private let voiceConfigManager: VoiceConfigManager
    @StateObject private var dictationHost: SayKeyDictationHost

    init() {
        let storage = UserDefaultsConfigStorage(suiteName: SharedAppGroup.resolve())
        let secrets = KeychainSecretStore(accessGroup: SharedKeychainAccessGroup.resolve())
        let refineManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            client: LLMClient()
        )
        let voiceManager = VoiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            connectionTester: GeminiVoiceConnectionTester()
        )
        self.configManager = refineManager
        self.voiceConfigManager = voiceManager
        self._dictationHost = StateObject(
            wrappedValue: SayKeyDictationHost(
                voiceConfigManager: voiceManager,
                refineConfigManager: refineManager
            )
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                configManager: configManager,
                voiceConfigManager: voiceConfigManager,
                dictationHost: dictationHost
            )
        }
    }
}
