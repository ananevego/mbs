import Foundation
import Carbon
import AppKit

/// Registers global keyboard shortcuts via Carbon EventHotKey (requires NO Accessibility permissions).
@MainActor
public final class HotkeyManager {
    public enum Action: UInt32, Sendable {
        case toggleRecord = 1
        case togglePause = 2
        case toggleMicMute = 3
    }

    public var onAction: ((Action) -> Void)?

    private let registrationBox = HotkeyRegistrationBox()
    private nonisolated(unsafe) static var activeManager: HotkeyManager?

    public init() {
        Self.activeManager = self
        installHandler()
        registerDefaultHotkeys()
    }

    deinit {
        registrationBox.unregisterAll()
    }

    private func installHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, let action = Action(rawValue: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }
            Task { @MainActor in
                HotkeyManager.activeManager?.onAction?(action)
            }
            return noErr
        }

        var handlerRef: EventHandlerRef?
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )
        registrationBox.setHandler(handlerRef)
    }

    private func registerDefaultHotkeys() {
        register(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | shiftKey), action: .toggleRecord)
        register(keyCode: UInt32(kVK_ANSI_8), modifiers: UInt32(cmdKey | shiftKey), action: .togglePause)
        register(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(cmdKey | shiftKey), action: .toggleMicMute)
    }

    private func register(keyCode: UInt32, modifiers: UInt32, action: Action) {
        let signature: OSType = 0x4D425331 // 'MBS1'
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            registrationBox.addHotKey(ref)
        }
    }
}

private final class HotkeyRegistrationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?

    func setHandler(_ handler: EventHandlerRef?) {
        lock.lock()
        eventHandlerRef = handler
        lock.unlock()
    }

    func addHotKey(_ ref: EventHotKeyRef) {
        lock.lock()
        hotKeyRefs.append(ref)
        lock.unlock()
    }

    func unregisterAll() {
        lock.lock()
        let refs = hotKeyRefs
        let handler = eventHandlerRef
        hotKeyRefs.removeAll()
        eventHandlerRef = nil
        lock.unlock()

        for ref in refs {
            UnregisterEventHotKey(ref)
        }
        if let handler {
            RemoveEventHandler(handler)
        }
    }
}
