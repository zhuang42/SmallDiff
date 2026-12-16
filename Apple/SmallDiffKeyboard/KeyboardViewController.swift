import SwiftUI
import UIKit
import SmallDiffCore

final class KeyboardViewController: UIInputViewController {
    private var model: KeyboardStateModel?
    private var hostingController: UIHostingController<SmallDiffKeyboardRootView>?
    private var draftDarwinObserver: VoiceDraftDarwinObserver?

    override func viewDidLoad() {
        super.viewDidLoad()

        let storage = UserDefaultsConfigStorage(suiteName: SharedAppGroup.resolve())
        let secrets = KeychainSecretStore(accessGroup: SharedKeychainAccessGroup.resolve())
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            client: LLMClient()
        )
        let voiceConfigManager = VoiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .iOSDefault,
            connectionTester: GeminiVoiceConnectionTester()
        )
        let proxyAdapter = LiveUITextDocumentProxyAdapter { [unowned self] in
            self.textDocumentProxy
        }
        let stateModel = KeyboardStateModel(
            proxy: proxyAdapter,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: LLMClient(),
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
        self.model = stateModel

        self.draftDarwinObserver = VoiceDraftDarwinObserver { [weak self] in
            self?.model?.refreshPendingDraftFromNotification()
        }

        let rootView = SmallDiffKeyboardRootView(
            model: stateModel,
            onStartVoiceCapture: { [weak self] in
                self?.openContainerForVoiceDictation()
            },
            onAdvanceNextKeyboard: { [weak self] in
                self?.advanceToNextInputMode()
            },
            nextKeyboardTarget: self,
            nextKeyboardAction: #selector(handleInputModeList(from:with:))
        )
        let host = UIHostingController(rootView: rootView)
        host.safeAreaRegions = []
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear

        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 248)
        ])
        host.didMove(toParent: self)
        self.hostingController = host
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model?.refreshOnAppear(
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Switching away or hiding keyboard immediately cancels in-flight requests so late results never write.
        model?.handleKeyboardDismissed()
    }

    override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        model?.closeDraft()
        model?.syncSelectionFromProxy()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        model?.closeDraft()
        model?.syncSelectionFromProxy()
    }

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        model?.closeDraft()
        model?.syncSelectionFromProxy()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model?.closeDraft()
        model?.syncSelectionFromProxy()
    }

    /// Opens the SmallDiff SayKey container app via `smalldiff://dictate` so the user can record
    /// bilingual voice audio with live mic access (blocked inside iOS keyboard extensions)
    /// and immediately return with the transcript ready to insert.
    private func openContainerForVoiceDictation() {
        guard hasFullAccess else { return }
        let url = VoiceHandoffBridge.dictateURL
        let modernSelector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: modernSelector) {
                typealias OpenFunc = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, Any?) -> Void
                let imp = current.method(for: modernSelector)
                let fn = unsafeBitCast(imp, to: OpenFunc.self)
                fn(current, modernSelector, url as NSURL, [:], nil)
                return
            }
            responder = current.next
        }
        extensionContext?.open(url, completionHandler: nil)
    }
}
