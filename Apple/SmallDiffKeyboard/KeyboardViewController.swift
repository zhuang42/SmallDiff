import SwiftUI
import UIKit
import SmallDiffCore

final class KeyboardViewController: UIInputViewController {
    private var model: KeyboardStateModel?
    private var hostingController: UIHostingController<SmallDiffKeyboardRootView>?
    private var isKeyboardVisible: Bool = false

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
        let proxyAdapter = LiveUITextDocumentProxyAdapter(
            provider: { [unowned self] in self.textDocumentProxy },
            readyProvider: { [weak self] in
                guard let self else { return false }
                return self.isKeyboardVisible && self.viewIfLoaded?.window != nil
            }
        )
        let stateModel = KeyboardStateModel(
            proxy: proxyAdapter,
            configManager: configManager,
            voiceConfigManager: voiceConfigManager,
            client: LLMClient(),
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            channel: .shared,
            enableDarwinObserver: true
        )
        self.model = stateModel

        let rootView = SmallDiffKeyboardRootView(
            model: stateModel,
            onOpenContainerURL: { [weak self] url in
                self?.openContainerURL(url)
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
        isKeyboardVisible = true
        model?.appear(
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isKeyboardVisible = true
        model?.appear(
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isKeyboardVisible = false
        model?.disappear()
    }

    override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        model?.syncSelectionFromProxy()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        model?.syncSelectionFromProxy()
    }

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        model?.syncSelectionFromProxy()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model?.syncSelectionFromProxy()
    }

    /// Opens the SmallDiff container app via `smalldiff://dictate` (arm background mic once)
    /// or `smalldiff://consent` (one-time cloud speech approval).
    private func openContainerURL(_ url: URL) {
        guard hasFullAccess else { return }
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
