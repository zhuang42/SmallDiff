import CoreFoundation
import Foundation
import SmallDiffCore

// MARK: - Deep-Link URL & Notification Constants

enum SayKeyBridgeURL {
    static let scheme = "smalldiff"
    static let dictateHost = "dictate"
    static let consentHost = "consent"

    /// Opens SmallDiff to arm background microphone keepalive so the user can tap ◀ Back
    /// and dictate directly inside any app's keyboard without further app-switching.
    static var dictateURL: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = dictateHost
        return components.url!
    }

    /// Opens SmallDiff to approve one-time external cloud speech consent (INV-06).
    static var consentURL: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = consentHost
        return components.url!
    }

    static func isDictateURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == dictateHost
    }

    static func isConsentURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == consentHost
    }
}

extension Notification.Name {
    static let smallDiffStartDictation = Notification.Name("com.smalldiff.ios.startDictation")
}

// MARK: - Bidirectional IPC Payloads (Keyboard <-> Container App)

/// Keyboard -> Container App command written atomically to `command.json`.
struct SayKeyCommand: Codable, Equatable, Sendable {
    enum Action: String, Codable, Equatable, Sendable {
        case start
        case stop
        case cancel
    }

    let id: Int64
    let action: Action
    /// Privacy-safe bounded suffix before cursor (<= 400 chars) for local AdaptiveVocabulary grounding only.
    let contextBefore: String?
    /// Non-empty when the user has selected text and wants single-pass Gemini Live voice editing.
    let selectedText: String?
    /// Preferred on-device dictation locale (e.g. `"zh-CN"` or `"en-US"`).
    let locale: String
    let timestamp: TimeInterval

    init(
        id: Int64,
        action: Action,
        contextBefore: String? = nil,
        selectedText: String? = nil,
        locale: String = "zh-CN",
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.action = action
        self.contextBefore = contextBefore.map { String($0.suffix(400)) }
        self.selectedText = selectedText
        self.locale = locale
        self.timestamp = timestamp
    }
}

/// Container App -> Keyboard live state written atomically to `state.json`.
struct SayKeyHostState: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Equatable, Sendable {
        case off
        case ready
        case recording
        case processing
        case done
        case failed
    }

    let phase: Phase
    /// Unix epoch timestamp until which the host background audio session is guaranteed alive.
    let aliveUntil: TimeInterval
    /// Unix epoch timestamp when the 5-minute idle background mic timer will auto-release.
    let idleExpiresAt: TimeInterval?
    /// Latest command ID acknowledged by the host.
    let commandID: Int64
    /// Normalized microphone RMS energy in `0...1` (throttled <= 10 Hz).
    let audioLevel: Float
    /// Active recording elapsed seconds (`0...60`).
    let elapsedSeconds: Int
    /// Live streaming partial/interim transcript shown right inside the keyboard.
    let partialText: String
    /// Monotonically increasing identifier incremented on every newly produced final transcript.
    let resultID: Int64
    /// Final transcript text. Cleared from disk immediately once keyboard writes `ack.json >= resultID`
    /// or after the 15-second retention window expires.
    let resultText: String?
    let resultTimestamp: TimeInterval?
    let engineBadge: String
    let isVoiceEdit: Bool
    let errorMessage: String?
    /// INV-06: true when cloud speech requires one-time host consent in the container app before sending audio.
    let needsCloudConsent: Bool

    static func off(engineBadge: String = "") -> SayKeyHostState {
        SayKeyHostState(
            phase: .off,
            aliveUntil: 0,
            idleExpiresAt: nil,
            commandID: 0,
            audioLevel: 0,
            elapsedSeconds: 0,
            partialText: "",
            resultID: 0,
            resultText: nil,
            resultTimestamp: nil,
            engineBadge: engineBadge,
            isVoiceEdit: false,
            errorMessage: nil,
            needsCloudConsent: false
        )
    }

    func isAlive(at now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        phase != .off && aliveUntil > now
    }
}

/// Keyboard -> Container App acknowledgement written atomically to `ack.json` (separate file from `command.json`
/// so acknowledgements never race with subsequent `.start` commands).
struct SayKeyAck: Codable, Equatable, Sendable {
    let resultID: Int64
    let timestamp: TimeInterval
}

// MARK: - Thread-Safe Cross-Process Darwin Signaling

enum SayKeyDarwinSignal {
    enum Kind: String, Sendable {
        case command = "com.smalldiff.saykey.command.v2"
        case state = "com.smalldiff.saykey.state.v2"
        case ack = "com.smalldiff.saykey.ack.v2"
    }

    static func post(_ kind: Kind) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(kind.rawValue as CFString),
            nil,
            nil,
            true
        )
    }
}

/// Thread-safe Darwin notification observer using an `NSLock`-guarded numeric token registry.
/// Eliminates raw unretained `self` pointers so concurrent notification delivery during `deinit`
/// can never cause a use-after-free.
final class DarwinSignalObserver {
    private static let lock = NSLock()
    private static var nextToken: UInt = 1
    private static var handlers: [UInt: @Sendable () -> Void] = [:]

    private let token: UInt
    private var isInvalidated = false

    init(kind: SayKeyDarwinSignal.Kind, onSignal: @escaping @MainActor () -> Void) {
        let assignedToken: UInt = Self.lock.withLock {
            let current = Self.nextToken
            Self.nextToken &+= 1
            if Self.nextToken == 0 {
                Self.nextToken = 1
            }
            Self.handlers[current] = {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        onSignal()
                    }
                }
            }
            return current
        }
        self.token = assignedToken

        guard let observerPtr = UnsafeRawPointer(bitPattern: assignedToken) else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observerPtr,
            { _, observer, _, _, _ in
                guard let observer else { return }
                DarwinSignalObserver.dispatch(token: UInt(bitPattern: observer))
            },
            kind.rawValue as CFString,
            nil,
            .deliverImmediately
        )
    }

    func invalidate() {
        let shouldRemove = Self.lock.withLock { () -> Bool in
            guard !isInvalidated else { return false }
            isInvalidated = true
            Self.handlers.removeValue(forKey: token)
            return true
        }
        guard shouldRemove, let observerPtr = UnsafeRawPointer(bitPattern: token) else { return }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observerPtr,
            nil,
            nil
        )
    }

    deinit {
        invalidate()
    }

    private static func dispatch(token: UInt) {
        let handler = lock.withLock { handlers[token] }
        handler?()
    }
}

// MARK: - Atomic App Group Bridge Channel

struct SayKeyBridgeChannel: Sendable {
    private let directory: URL?
    private let now: @Sendable () -> Date
    private let postSignal: @Sendable (SayKeyDarwinSignal.Kind) -> Void

    static var shared: SayKeyBridgeChannel {
        let groupID = SharedAppGroup.resolve()
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        return SayKeyBridgeChannel(directory: container?.appendingPathComponent("Library/Caches/SayKeyBridge", isDirectory: true))
    }

    init(
        directory: URL?,
        now: @escaping @Sendable () -> Date = { Date() },
        postSignal: @escaping @Sendable (SayKeyDarwinSignal.Kind) -> Void = { SayKeyDarwinSignal.post($0) }
    ) {
        self.directory = directory
        self.now = now
        self.postSignal = postSignal
    }

    var isAvailable: Bool {
        directory != nil
    }

    func writeCommand(_ command: SayKeyCommand) {
        guard let url = fileURL("command.json") else { return }
        writeAtomicJSON(command, to: url)
        postSignal(.command)
    }

    func readCommand() -> SayKeyCommand? {
        guard let url = fileURL("command.json") else { return nil }
        return readJSON(SayKeyCommand.self, from: url)
    }

    func writeState(_ state: SayKeyHostState, notify: Bool = true) {
        guard let url = fileURL("state.json") else { return }
        writeAtomicJSON(state, to: url)
        if notify {
            postSignal(.state)
        }
    }

    func readState() -> SayKeyHostState? {
        guard let url = fileURL("state.json") else { return nil }
        return readJSON(SayKeyHostState.self, from: url)
    }

    func writeAck(resultID: Int64) {
        guard let url = fileURL("ack.json") else { return }
        let ack = SayKeyAck(resultID: resultID, timestamp: now().timeIntervalSince1970)
        writeAtomicJSON(ack, to: url)
        postSignal(.ack)
    }

    func readAck() -> SayKeyAck? {
        guard let url = fileURL("ack.json") else { return nil }
        return readJSON(SayKeyAck.self, from: url)
    }

    func clearCommandFile() {
        guard let url = fileURL("command.json") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func clearSessionFiles(engineBadge: String = "") {
        writeState(.off(engineBadge: engineBadge), notify: true)
        if let cmdURL = fileURL("command.json") {
            try? FileManager.default.removeItem(at: cmdURL)
        }
        if let ackURL = fileURL("ack.json") {
            try? FileManager.default.removeItem(at: ackURL)
        }
    }

    private func fileURL(_ name: String) -> URL? {
        directory?.appendingPathComponent(name, isDirectory: false)
    }

    private func writeAtomicJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(value)
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let options: Data.WritingOptions = [.atomic]
            #endif
            try data.write(to: url, options: options)
        } catch {
            // Best-effort atomic IPC write; next heartbeat or user action retries cleanly.
        }
    }

    private func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
