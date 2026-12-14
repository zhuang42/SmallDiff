import Foundation

/// Cross-platform deterministic Push-to-Talk state machine for macOS single-key Voice Dictation
/// (`Hold Right ⌥` or `Hold Fn`).
///
/// Guarantees:
/// - Quick accidental modifier taps (< `armDelaySeconds`) never start recording.
/// - Modifier + key chords (`Right ⌥ + C`, `⌥⇧R`, `⌘C`, etc.) immediately disarm and pass through cleanly.
/// - Left Option (`keyCode == 58`) never fires when `.holdRightOption` (`keyCode == 61`) is active.
/// - Releasing the held key while active stops recording and inserts the transcript cleanly.
public struct PushToTalkModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let option = PushToTalkModifiers(rawValue: 1 << 0)
    public static let shift = PushToTalkModifiers(rawValue: 1 << 1)
    public static let control = PushToTalkModifiers(rawValue: 1 << 2)
    public static let command = PushToTalkModifiers(rawValue: 1 << 3)
    public static let function = PushToTalkModifiers(rawValue: 1 << 4)
}

public enum PushToTalkAction: Equatable, Sendable {
    case none
    case scheduleArm(token: UUID, delaySeconds: TimeInterval)
    case cancelArm
    case startDictation
    case finishDictation(tooShort: Bool)
    case cancelDictation
}

public struct PushToTalkStateMachine: Sendable {
    /// Virtual key codes matching Carbon `HIToolbox/Events.h`.
    public static let rightOptionKeyCode: UInt16 = 61 // kVK_RightOption (0x3D)
    public static let leftOptionKeyCode: UInt16 = 58  // kVK_Option (0x3A)
    public static let functionKeyCode: UInt16 = 63    // kVK_Function (0x3F)
    public static let escapeKeyCode: UInt16 = 53      // kVK_Escape (0x35)

    public enum Phase: Equatable, Sendable {
        case idle
        case arming(token: UUID)
        case active(startedAt: Date)
    }

    public private(set) var mode: VoiceTriggerMode
    public private(set) var phase: Phase = .idle
    public let armDelaySeconds: TimeInterval
    public let minimumActiveSeconds: TimeInterval

    public init(
        mode: VoiceTriggerMode = .holdRightOption,
        armDelaySeconds: TimeInterval = 0.16,
        minimumActiveSeconds: TimeInterval = 0.25
    ) {
        self.mode = mode
        self.armDelaySeconds = armDelaySeconds
        self.minimumActiveSeconds = minimumActiveSeconds
    }

    public mutating func setMode(_ newMode: VoiceTriggerMode) -> PushToTalkAction {
        guard newMode != mode else { return .none }
        mode = newMode
        return reset()
    }

    public mutating func reset() -> PushToTalkAction {
        let prev = phase
        phase = .idle
        switch prev {
        case .idle:
            return .none
        case .arming:
            return .cancelArm
        case .active:
            return .cancelDictation
        }
    }

    /// Processes a modifier `flagsChanged` event.
    public mutating func handleFlagsChanged(
        keyCode: UInt16,
        modifiers: PushToTalkModifiers,
        now: Date = Date()
    ) -> PushToTalkAction {
        guard mode != .toggleShortcutOnly else {
            return .none
        }

        let targetKeyCode: UInt16
        let targetFlag: PushToTalkModifiers
        let disallowedFlags: PushToTalkModifiers

        switch mode {
        case .holdRightOption:
            targetKeyCode = Self.rightOptionKeyCode
            targetFlag = .option
            disallowedFlags = [.shift, .control, .command]
        case .holdFn:
            targetKeyCode = Self.functionKeyCode
            targetFlag = .function
            disallowedFlags = [.option, .shift, .control, .command]
        case .toggleShortcutOnly:
            return .none
        }

        let hasDisallowed = !modifiers.intersection(disallowedFlags).isEmpty
        let targetPressed = modifiers.contains(targetFlag)

        switch phase {
        case .idle:
            // Only arm when the EXACT trigger key is pressed alone without any competing modifiers.
            guard keyCode == targetKeyCode, targetPressed, !hasDisallowed else {
                return .none
            }
            let token = UUID()
            phase = .arming(token: token)
            return .scheduleArm(token: token, delaySeconds: armDelaySeconds)

        case .arming:
            // Disarm immediately if target released OR another modifier was combined (e.g. Option+Shift).
            if !targetPressed || hasDisallowed || keyCode != targetKeyCode {
                phase = .idle
                return .cancelArm
            }
            return .none

        case .active(let startedAt):
            // Release of the target modifier finishes dictation cleanly.
            if !targetPressed || keyCode == targetKeyCode && !targetPressed {
                phase = .idle
                let elapsed = now.timeIntervalSince(startedAt)
                return .finishDictation(tooShort: elapsed < minimumActiveSeconds)
            }
            return .none
        }
    }

    /// Fires when the scheduled arm timer expires without interruption.
    public mutating func handleArmTimerFired(token: UUID, now: Date = Date()) -> PushToTalkAction {
        guard case .arming(let expected) = phase, expected == token else {
            return .none
        }
        phase = .active(startedAt: now)
        return .startDictation
    }

    /// Processes any non-modifier `keyDown` event so modifier+key chords never misfire dictation.
    public mutating func handleKeyDown(keyCode: UInt16) -> PushToTalkAction {
        switch phase {
        case .idle:
            return .none
        case .arming:
            // User typed a chord like Right ⌥ + letter -> immediately cancel arm!
            phase = .idle
            return .cancelArm
        case .active:
            if keyCode == Self.escapeKeyCode {
                phase = .idle
                return .cancelDictation
            }
            return .none
        }
    }
}
