#if os(iOS)
import CoreFoundation
import Foundation

/// Cross-process URL & Darwin notification bridge connecting the SmallDiff Voice Keyboard
/// and the SayKey container app.
enum VoiceHandoffBridge {
    static let urlScheme = "smalldiff"
    static let dictateHost = "dictate"
    static let draftReadyDarwinName = "com.smalldiff.voice.draftReady"

    static var dictateURL: URL {
        URL(string: "\(urlScheme)://\(dictateHost)")!
    }

    static func isDictateURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == urlScheme && url.host?.lowercased() == dictateHost
    }

    static func notifyDraftReady() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(draftReadyDarwinName as CFString),
            nil,
            nil,
            true
        )
    }
}

/// Lightweight lifetime-managed Darwin notification observer for the keyboard extension.
final class VoiceDraftDarwinObserver {
    private let callback: @MainActor () -> Void
    private var isRegistered = false

    init(onDraftReady: @escaping @MainActor () -> Void) {
        self.callback = onDraftReady
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observerPtr, _, _, _ in
                guard let observerPtr else { return }
                let instance = Unmanaged<VoiceDraftDarwinObserver>.fromOpaque(observerPtr).takeUnretainedValue()
                Task { @MainActor in
                    instance.callback()
                }
            },
            VoiceHandoffBridge.draftReadyDarwinName as CFString,
            nil,
            .deliverImmediately
        )
        self.isRegistered = true
    }

    deinit {
        guard isRegistered else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveEveryObserver(center, observer)
    }
}

extension Notification.Name {
    static let smallDiffStartDictation = Notification.Name("com.smalldiff.ios.startDictation")
}
#endif
