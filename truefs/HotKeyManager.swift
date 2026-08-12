//
//  HotKeyManager.swift
//  truefs
//
//  Global hotkey via Carbon's RegisterEventHotKey.
//
//  Carbon is ancient but it is still the only *public*, non-deprecated-in-
//  practice way to get a system-wide shortcut without asking for Input
//  Monitoring permission. CGEventTap would work too, but it requires a second
//  TCC grant and sees every keystroke the user types — far too invasive for a
//  window-snapping utility. RegisterEventHotKey needs no permission at all.
//
//  Default shortcut: Option + Command + F.
//

import AppKit
import Carbon.HIToolbox

@MainActor
final class HotKeyManager {

    /// Four-char code 'OVNH', used to recognise our own hotkey events.
    private static let signature: OSType = 0x4F564E48

    /// The C event callback cannot capture context, so it reaches the live
    /// instance through this. Only ever touched on the main thread.
    nonisolated(unsafe) private static weak var current: HotKeyManager?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var action: (() -> Void)?

    /// Option + Command + F. `nonisolated` so they can be used as default
    /// argument values, which are evaluated outside the actor.
    nonisolated static let defaultKeyCode = UInt32(kVK_ANSI_F)
    nonisolated static let defaultModifiers = UInt32(cmdKey | optionKey)

    init() {
        HotKeyManager.current = self
    }

    deinit {
        // Carbon resources must be released even if unregister() was missed.
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }

    /// Registers the shortcut. Returns false if another app already owns it.
    @discardableResult
    func register(
        keyCode: UInt32 = defaultKeyCode,
        modifiers: UInt32 = defaultModifiers,
        action: @escaping () -> Void
    ) -> Bool {
        unregister()
        self.action = action

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            HotKeyManager.eventHandler,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        guard handlerStatus == noErr else {
            Log.hotkey.error("InstallEventHandler failed (\(handlerStatus))")
            return false
        }

        let hotKeyID = EventHotKeyID(signature: HotKeyManager.signature, id: 1)
        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr else {
            // Most commonly: the combination is already taken system-wide.
            Log.hotkey.error("RegisterEventHotKey failed (\(registerStatus)) — shortcut may be in use by another app")
            return false
        }

        Log.hotkey.info("Registered global hotkey ⌥⌘F")
        return true
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        action = nil
    }

    fileprivate func fire() {
        action?()
    }

    /// Captures nothing, so it converts cleanly to a C function pointer.
    private static let eventHandler: EventHandlerUPP = { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }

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
        guard status == noErr, hotKeyID.signature == HotKeyManager.signature else {
            return OSStatus(eventNotHandledErr)
        }

        // Carbon delivers on the main thread already, but hop explicitly so
        // the MainActor isolation is provable to the compiler.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { HotKeyManager.current?.fire() }
        }
        return noErr
    }
}
