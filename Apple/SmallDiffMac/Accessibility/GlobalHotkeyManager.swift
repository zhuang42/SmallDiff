import Carbon.HIToolbox
import Foundation

/// Registers lightweight global keyboard shortcuts via Carbon `RegisterEventHotKey`:
/// - `Option + Shift + R`: Refine selection / current sentence
/// - `Option + Shift + V`: SayKey Live voice dictation or single-pass voice edit on selection
/// Does not require Input Monitoring permission.
final class GlobalHotkeyManager {
    private static let signature: OSType = 0x534D4446 // 'SMDF'
    private static let refineHotkeyIDValue: UInt32 = 1
    private static let voiceHotkeyIDValue: UInt32 = 2

    private var eventHandler: EventHandlerRef?
    private var refineHotKeyRef: EventHotKeyRef?
    private var voiceHotKeyRef: EventHotKeyRef?
    private let onTrigger: @MainActor () -> Void
    private let onVoiceTrigger: @MainActor () -> Void

    init(
        onTrigger: @escaping @MainActor () -> Void,
        onVoiceTrigger: @escaping @MainActor () -> Void = {}
    ) {
        self.onTrigger = onTrigger
        self.onVoiceTrigger = onVoiceTrigger
    }

    deinit {
        unregister()
    }

    var isRegistered: Bool {
        refineHotKeyRef != nil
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
    }

    func unregister() {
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
}
