import AppKit
import Carbon.HIToolbox
import Foundation
import SmallDiffCore

/// Registers global keyboard shortcuts via Carbon `RegisterEventHotKey`
/// AND Push-to-Talk `Right ⌥` monitoring via an Accessibility-backed `CGEventTap` (`.defaultTap`):
/// - `Option + Shift + R`: Refine selection / current sentence
/// - `Option + Shift + V`: SayKey Live voice dictation or single-pass voice edit (toggle)
/// - `Hold Right ⌥`: Single-key Push-to-Talk dictation (hold to speak, release to insert)
///
/// Why `CGEventTap` (`.defaultTap`) instead of `NSEvent.addGlobalMonitorForEvents`:
/// - On macOS 15–26, `.defaultTap` routes through `Accessibility` (the single permission SmallDiff
///   already requests), avoiding a separate `Input Monitoring` gate.
/// - Can be installed dynamically the instant Accessibility flips to `.trusted` without relaunching.
/// - Receives both global and local `.flagsChanged`/`.keyDown` events in one stream, passes every
///   event through untouched, and automatically re-enables itself if WindowServer disables the tap.
final class GlobalHotkeyManager {
    private static let signature: OSType = 0x534D4446 // 'SMDF'
    private static let refineHotkeyIDValue: UInt32 = 1
    private static let voiceHotkeyIDValue: UInt32 = 2
    private static let leftAltDeviceMask: UInt64 = 0x0000_0020  // NX_DEVICELALTKEYMASK
    private static let rightAltDeviceMask: UInt64 = 0x0000_0040 // NX_DEVICERALTKEYMASK

    private var eventHandler: EventHandlerRef?
    private var refineHotKeyRef: EventHotKeyRef?
    private var voiceHotKeyRef: EventHotKeyRef?

    private var pttEventTap: CFMachPort?
    private var pttRunLoopSource: CFRunLoopSource?
    private var pttStateMachine: PushToTalkStateMachine
    private var pttArmWorkItem: DispatchWorkItem?

    private let onTrigger: @MainActor () -> Void
    private let onVoiceTrigger: @MainActor () -> Void
    private let onVoicePushToTalkStart: @MainActor () -> Void
    private let onVoicePushToTalkFinish: @MainActor (Bool) -> Void
    private let onVoicePushToTalkCancel: @MainActor () -> Void

    init(
        voiceTriggerMode: VoiceTriggerMode = .holdRightOption,
        armDelaySeconds: TimeInterval = 0.16,
        minimumActiveSeconds: TimeInterval = 0.25,
        onTrigger: @escaping @MainActor () -> Void,
        onVoiceTrigger: @escaping @MainActor () -> Void = {},
        onVoicePushToTalkStart: @escaping @MainActor () -> Void = {},
        onVoicePushToTalkFinish: @escaping @MainActor (Bool) -> Void = { _ in },
        onVoicePushToTalkCancel: @escaping @MainActor () -> Void = {}
    ) {
        self.pttStateMachine = PushToTalkStateMachine(
            mode: voiceTriggerMode,
            armDelaySeconds: armDelaySeconds,
            minimumActiveSeconds: minimumActiveSeconds
        )
        self.onTrigger = onTrigger
        self.onVoiceTrigger = onVoiceTrigger
        self.onVoicePushToTalkStart = onVoicePushToTalkStart
        self.onVoicePushToTalkFinish = onVoicePushToTalkFinish
        self.onVoicePushToTalkCancel = onVoicePushToTalkCancel
    }

    deinit {
        unregister()
    }

    var isRegistered: Bool {
        refineHotKeyRef != nil
    }

    var isPushToTalkTapActive: Bool {
        pttEventTap != nil
    }

    func register() {
        guard refineHotKeyRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let handler: EventHandlerUPP = { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var pressedID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &pressedID
            )
            guard status == noErr,
                  pressedID.signature == GlobalHotkeyManager.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            if pressedID.id == GlobalHotkeyManager.refineHotkeyIDValue {
                Task { @MainActor in
                    manager.onTrigger()
                }
                return noErr
            }
            if pressedID.id == GlobalHotkeyManager.voiceHotkeyIDValue {
                Task { @MainActor in
                    manager.onVoiceTrigger()
                }
                return noErr
            }
            return OSStatus(eventNotHandledErr)
        }

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventSpec,
            selfPtr,
            &eventHandler
        )
        guard installStatus == noErr else { return }

        let modifiers = UInt32(optionKey | shiftKey)

        let refineID = EventHotKeyID(signature: Self.signature, id: Self.refineHotkeyIDValue)
        let regRefine = RegisterEventHotKey(
            UInt32(kVK_ANSI_R),
            modifiers,
            refineID,
            GetApplicationEventTarget(),
            0,
            &refineHotKeyRef
        )
        if regRefine != noErr {
            unregister()
            return
        }

        let voiceID = EventHotKeyID(signature: Self.signature, id: Self.voiceHotkeyIDValue)
        _ = RegisterEventHotKey(
            UInt32(kVK_ANSI_V),
            modifiers,
            voiceID,
            GetApplicationEventTarget(),
            0,
            &voiceHotKeyRef
        )

        _ = ensurePushToTalkTapActive()
    }

    func unregister() {
        stopPushToTalkTap()

        if let voiceHotKeyRef {
            UnregisterEventHotKey(voiceHotKeyRef)
            self.voiceHotKeyRef = nil
        }
        if let refineHotKeyRef {
            UnregisterEventHotKey(refineHotKeyRef)
            self.refineHotKeyRef = nil
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    // MARK: - Accessibility-Backed Push-to-Talk CGEventTap

    /// Installs (or verifies) the session-level `CGEventTap` for `Hold Right ⌥`.
    /// Safe to call repeatedly whenever Accessibility trust transitions to `.trusted`.
    @discardableResult
    func ensurePushToTalkTapActive() -> Bool {
        if let tap = pttEventTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return true
        }

        let mask = CGEventMask(
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue)
        )
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = manager.pttEventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            let keyCode = UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            switch type {
            case .flagsChanged:
                let modifiers = GlobalHotkeyManager.mapModifiers(event.flags, keyCode: keyCode)
                DispatchQueue.main.async { [weak manager] in
                    manager?.processPushToTalkFlagsChanged(keyCode: keyCode, modifiers: modifiers)
                }
            case .keyDown:
                DispatchQueue.main.async { [weak manager] in
                    manager?.processPushToTalkKeyDown(keyCode: keyCode)
                }
            default:
                break
            }

            // Always pass every event straight through untouched.
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        pttEventTap = tap
        pttRunLoopSource = source
        return true
    }

    func stopPushToTalkTap() {
        pttArmWorkItem?.cancel()
        pttArmWorkItem = nil
        _ = pttStateMachine.reset()

        if let tap = pttEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            pttEventTap = nil
        }
        if let source = pttRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            pttRunLoopSource = nil
        }
    }

    // MARK: - Push-to-Talk State Dispatch (Testable)

    func processPushToTalkFlagsChanged(
        keyCode: UInt16,
        modifiers: PushToTalkModifiers,
        now: Date = Date()
    ) {
        let action = pttStateMachine.handleFlagsChanged(
            keyCode: keyCode,
            modifiers: modifiers,
            now: now
        )
        executePTTAction(action)
    }

    func processPushToTalkKeyDown(keyCode: UInt16) {
        let action = pttStateMachine.handleKeyDown(keyCode: keyCode)
        executePTTAction(action)
    }

    private func executePTTAction(_ action: PushToTalkAction) {
        switch action {
        case .none:
            break
        case .scheduleArm(let token, let delaySeconds):
            pttArmWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let fired = self.pttStateMachine.handleArmTimerFired(token: token)
                self.executePTTAction(fired)
            }
            pttArmWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: work)
        case .cancelArm:
            pttArmWorkItem?.cancel()
            pttArmWorkItem = nil
        case .startDictation:
            pttArmWorkItem = nil
            Task { @MainActor [weak self] in
                self?.onVoicePushToTalkStart()
            }
        case .finishDictation(let tooShort):
            pttArmWorkItem?.cancel()
            pttArmWorkItem = nil
            Task { @MainActor [weak self] in
                self?.onVoicePushToTalkFinish(tooShort)
            }
        case .cancelDictation:
            pttArmWorkItem?.cancel()
            pttArmWorkItem = nil
            Task { @MainActor [weak self] in
                self?.onVoicePushToTalkCancel()
            }
        }
    }

    static func mapModifiers(_ flags: CGEventFlags, keyCode: UInt16) -> PushToTalkModifiers {
        var result: PushToTalkModifiers = []
        if flags.contains(.maskAlternate) {
            // If both Option keys were pressed and Right Option was just released while Left Option remains held,
            // device bits show ONLY leftAltDeviceMask; clear `.option` so Push-to-Talk finishes immediately.
            let deviceAltBits = flags.rawValue & (leftAltDeviceMask | rightAltDeviceMask)
            let rightOptionExplicitlyReleased =
                (keyCode == PushToTalkStateMachine.rightOptionKeyCode) &&
                (deviceAltBits == leftAltDeviceMask)
            if !rightOptionExplicitlyReleased {
                result.insert(.option)
            }
        }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskSecondaryFn) { result.insert(.function) }
        return result
    }
}
