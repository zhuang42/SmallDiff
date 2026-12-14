import AppKit
import Carbon.HIToolbox
import Foundation
import SmallDiffCore

/// Registers lightweight global keyboard shortcuts via Carbon `RegisterEventHotKey`
/// AND passive modifier Push-to-Talk monitoring (`Hold Right ⌥` or `Hold Fn`):
/// - `Option + Shift + R`: Refine selection / current sentence
/// - `Option + Shift + V`: SayKey Live voice dictation or single-pass voice edit (toggle)
/// - `Hold Right ⌥` / `Hold Fn`: Single-key Push-to-Talk dictation (hold to speak, release to insert)
final class GlobalHotkeyManager {
    private static let signature: OSType = 0x534D4446 // 'SMDF'
    private static let refineHotkeyIDValue: UInt32 = 1
    private static let voiceHotkeyIDValue: UInt32 = 2

    private var eventHandler: EventHandlerRef?
    private var refineHotKeyRef: EventHotKeyRef?
    private var voiceHotKeyRef: EventHotKeyRef?

    private var globalModifierMonitor: Any?
    private var localModifierMonitor: Any?
    private var pttStateMachine: PushToTalkStateMachine
    private var pttArmWorkItem: DispatchWorkItem?

    private let onTrigger: @MainActor () -> Void
    private let onVoiceTrigger: @MainActor () -> Void
    private let onVoicePushToTalkStart: @MainActor () -> Void
    private let onVoicePushToTalkFinish: @MainActor (Bool) -> Void
    private let onVoicePushToTalkCancel: @MainActor () -> Void

    init(
        voiceTriggerMode: VoiceTriggerMode = .holdRightOption,
        onTrigger: @escaping @MainActor () -> Void,
        onVoiceTrigger: @escaping @MainActor () -> Void = {},
        onVoicePushToTalkStart: @escaping @MainActor () -> Void = {},
        onVoicePushToTalkFinish: @escaping @MainActor (Bool) -> Void = { _ in },
        onVoicePushToTalkCancel: @escaping @MainActor () -> Void = {}
    ) {
        self.pttStateMachine = PushToTalkStateMachine(mode: voiceTriggerMode)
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

    func updateVoiceTriggerMode(_ mode: VoiceTriggerMode) {
        let apply = { [weak self] in
            guard let self else { return }
            let action = self.pttStateMachine.setMode(mode)
            self.executePTTAction(action)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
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

        installPushToTalkMonitors()
    }

    func unregister() {
        removePushToTalkMonitors()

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

    // MARK: - Passive Push-to-Talk Modifier Monitoring

    private func installPushToTalkMonitors() {
        guard globalModifierMonitor == nil, localModifierMonitor == nil else { return }

        globalModifierMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            self?.handleModifierOrKeyEvent(event)
        }

        localModifierMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            self?.handleModifierOrKeyEvent(event)
            return event
        }
    }

    private func removePushToTalkMonitors() {
        pttArmWorkItem?.cancel()
        pttArmWorkItem = nil
        _ = pttStateMachine.reset()

        if let globalModifierMonitor {
            NSEvent.removeMonitor(globalModifierMonitor)
            self.globalModifierMonitor = nil
        }
        if let localModifierMonitor {
            NSEvent.removeMonitor(localModifierMonitor)
            self.localModifierMonitor = nil
        }
    }

    private func handleModifierOrKeyEvent(_ event: NSEvent) {
        let keyCode = event.keyCode
        let type = event.type
        let modifiers = Self.mapModifiers(event.modifierFlags)

        let dispatch = { [weak self] in
            guard let self else { return }
            let action: PushToTalkAction
            switch type {
            case .flagsChanged:
                action = self.pttStateMachine.handleFlagsChanged(
                    keyCode: keyCode,
                    modifiers: modifiers
                )
            case .keyDown:
                action = self.pttStateMachine.handleKeyDown(keyCode: keyCode)
            default:
                action = .none
            }
            self.executePTTAction(action)
        }

        if Thread.isMainThread {
            dispatch()
        } else {
            DispatchQueue.main.async(execute: dispatch)
        }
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

    private static func mapModifiers(_ flags: NSEvent.ModifierFlags) -> PushToTalkModifiers {
        var result: PushToTalkModifiers = []
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.function) { result.insert(.function) }
        return result
    }
}
