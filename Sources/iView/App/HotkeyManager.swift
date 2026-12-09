import AppKit
import Carbon.HIToolbox

/// System-wide hotkeys through Carbon's RegisterEventHotKey, which (unlike event taps)
/// needs no Accessibility permission and works while another app is focused.
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: HotkeyAction] = [:]
    private var eventHandler: EventHandlerRef?
    private var onAction: ((HotkeyAction) -> Void)?
    private var current: [HotkeyAction: KeyCombo] = [:]
    private(set) var isSuspended = false

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard status == noErr else { return status }
            MainActor.assumeIsolated {
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                mgr.fire(hk.id)
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        if status != noErr {
            Log.warning(.hotkeys, "Could not install Carbon hotkey handler (\(status))")
        }
    }

    func register(_ map: [HotkeyAction: KeyCombo], handler: @escaping (HotkeyAction) -> Void) {
        onAction = handler
        current = map
        if !isSuspended { apply(map) }
    }

    /// Temporarily releases all hotkeys, e.g. while the user records a new binding.
    func suspend() { isSuspended = true; unregisterAll() }
    func resume() { isSuspended = false; apply(current) }

    private func apply(_ map: [HotkeyAction: KeyCombo]) {
        unregisterAll()
        let signature = OSType(0x6956_6577) // 'iVew'
        for (index, action) in HotkeyAction.allCases.enumerated() {
            guard let combo = map[action] else { continue }
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                actions[id] = action
            } else {
                Log.warning(.hotkeys, "Could not register hotkey \(combo.display) for \(action.rawValue) (\(status))")
            }
        }
    }

    private func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
    }

    private func fire(_ id: UInt32) {
        guard let action = actions[id] else { return }
        DispatchQueue.main.async { self.onAction?(action) }
    }

    /// Converts AppKit modifier flags to the Carbon mask RegisterEventHotKey expects.
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }
}
