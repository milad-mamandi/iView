import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// System-wide hotkeys through Carbon's RegisterEventHotKey (needs no Accessibility permission),
/// plus global mouse-button shortcuts via CGEvent tap (or NSEvent monitor fallback without Accessibility).
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    static let signature = OSType(0x6956_6577) // 'iVew'
    static let escapeSignature = OSType(0x6945_7363) // 'iEsc'
    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: HotkeyAction] = [:]
    private var eventHandler: EventHandlerRef?
    private var onAction: ((HotkeyAction) -> Void)?
    private var current: [HotkeyAction: KeyCombo] = [:]
    private(set) var isSuspended = false

    private var escapeRef: EventHotKeyRef?
    private var onEscape: (() -> Void)?

    private var mouseTap: CFMachPort?
    private var mouseRunLoopSource: CFRunLoopSource?
    private var mouseGlobalMonitor: Any?
    private var mouseLocalMonitor: Any?
    private var mouseBindings: [HotkeyAction: KeyCombo] = [:]
    private var swallowedMouseButtons: Set<Int> = []

    var mouseSwallowingActive: Bool { mouseTap != nil }

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                if hk.signature == HotkeyManager.escapeSignature {
                    mgr.fireEscape()
                    return noErr
                }
                guard hk.signature == HotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
                mgr.fire(hk.id)
                return noErr
            }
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

    /// Re-applies shortcuts after Accessibility permission changes so mouse click swallowing activates immediately.
    func refreshMouseTap() {
        if !isSuspended { apply(current) }
    }

    /// Temporarily releases all hotkeys, e.g. while the user records a new binding.
    func suspend() { isSuspended = true; unregisterAll() }
    func resume() { isSuspended = false; apply(current) }

    /// Registers a temporary global Escape handler (used by partial screenshot selection) on the shared Carbon handler.
    func registerTemporaryEscape(_ handler: @escaping () -> Void) -> () -> Void {
        unregisterTemporaryEscape()
        onEscape = handler
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_Escape), 0,
                                         EventHotKeyID(signature: Self.escapeSignature, id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            escapeRef = ref
        } else {
            Log.warning(.hotkeys, "Could not register temporary Escape hotkey (\(status))")
        }
        return { [weak self] in
            MainActor.assumeIsolated {
                self?.unregisterTemporaryEscape()
            }
        }
    }

    private func unregisterTemporaryEscape() {
        if let escapeRef { UnregisterEventHotKey(escapeRef) }
        escapeRef = nil
        onEscape = nil
    }

    private func fireEscape() {
        guard let handler = onEscape else { return }
        DispatchQueue.main.async { handler() }
    }

    private func apply(_ map: [HotkeyAction: KeyCombo]) {
        unregisterAll()
        for (index, action) in HotkeyAction.allCases.enumerated() {
            guard let combo = map[action], !combo.isMouse else { continue }
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                actions[id] = action
            } else {
                Log.warning(.hotkeys, "Could not register hotkey \(combo.display) for \(action.rawValue) (\(status))")
            }
        }
        mouseBindings = map.filter { $0.value.isMouse }
        if !mouseBindings.isEmpty { installMouseListeners() }
    }

    private func installMouseListeners() {
        let buttons = Set(mouseBindings.values.compactMap(\.mouseButton))
        let hasLeft = buttons.contains(KeyCombo.leftMouseButton)
        let hasRight = buttons.contains(KeyCombo.rightMouseButton)
        let hasOther = buttons.contains { $0 >= KeyCombo.middleMouseButton }

        var mask: CGEventMask = 0
        if hasLeft {
            mask |= (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        }
        if hasRight {
            mask |= (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.rightMouseUp.rawValue)
        }
        if hasOther {
            mask |= (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
        }
        guard mask != 0 else { return }

        let callback: CGEventTapCallBack = { _, type, event, userData in
            guard let userData else { return Unmanaged.passUnretained(event) }
            return MainActor.assumeIsolated {
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                return mgr.handleTapEvent(type: type, event: event)
            }
        }

        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                       eventsOfInterest: mask, callback: callback,
                                       userInfo: Unmanaged.passUnretained(self).toOpaque()),
           let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
            mouseTap = tap
            mouseRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }

        // Without Accessibility permission, CGEvent.tapCreate returns nil; fall back to NSEvent monitors
        // so mouse buttons still trigger shortcuts (without swallowing clicks in other apps).
        var eventMask: NSEvent.EventTypeMask = []
        if hasLeft { eventMask.insert(.leftMouseDown) }
        if hasRight { eventMask.insert(.rightMouseDown) }
        if hasOther { eventMask.insert(.otherMouseDown) }
        mouseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
            let button = event.buttonNumber
            let mods = Self.carbonModifiers(event.modifierFlags)
            MainActor.assumeIsolated {
                _ = self?.handleMouseButton(button, modifiers: mods)
            }
        }
        mouseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            let button = event.buttonNumber
            let mods = Self.carbonModifiers(event.modifierFlags)
            let handled = MainActor.assumeIsolated {
                self?.handleMouseButton(button, modifiers: mods) == true
            }
            return handled ? nil : event
        }
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = mouseTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let button: Int
        let isDown: Bool
        switch type {
        case .leftMouseDown: button = KeyCombo.leftMouseButton; isDown = true
        case .leftMouseUp: button = KeyCombo.leftMouseButton; isDown = false
        case .rightMouseDown: button = KeyCombo.rightMouseButton; isDown = true
        case .rightMouseUp: button = KeyCombo.rightMouseButton; isDown = false
        case .otherMouseDown:
            button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            isDown = true
        case .otherMouseUp:
            button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            isDown = false
        default:
            return Unmanaged.passUnretained(event)
        }

        if !isDown {
            if swallowedMouseButtons.remove(button) != nil { return nil }
            return Unmanaged.passUnretained(event)
        }

        let mods = Self.carbonModifiers(from: event.flags)
        if let action = Self.matchMouse(button: button, modifiers: mods, in: mouseBindings) {
            swallowedMouseButtons.insert(button)
            DispatchQueue.main.async { self.onAction?(action) }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    @discardableResult
    private func handleMouseButton(_ button: Int, modifiers mods: UInt32) -> Bool {
        guard let action = Self.matchMouse(button: button, modifiers: mods, in: mouseBindings) else { return false }
        DispatchQueue.main.async { self.onAction?(action) }
        return true
    }

    private func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
        mouseBindings.removeAll()
        swallowedMouseButtons.removeAll()
        if let source = mouseRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            mouseRunLoopSource = nil
        }
        if let tap = mouseTap {
            CFMachPortInvalidate(tap)
            mouseTap = nil
        }
        if let monitor = mouseGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            mouseGlobalMonitor = nil
        }
        if let monitor = mouseLocalMonitor {
            NSEvent.removeMonitor(monitor)
            mouseLocalMonitor = nil
        }
    }

    private func fire(_ id: UInt32) {
        guard let action = actions[id] else { return }
        DispatchQueue.main.async { self.onAction?(action) }
    }

    /// Matches a mouse click against registered mouse shortcuts in deterministic `HotkeyAction` order.
    static func matchMouse(button: Int, modifiers: UInt32, in map: [HotkeyAction: KeyCombo]) -> HotkeyAction? {
        let normMods = modifiers & KeyCombo.allModifiersMask
        for action in HotkeyAction.allCases {
            guard let combo = map[action], combo.mouseButton == button,
                  (combo.modifiers & KeyCombo.allModifiersMask) == normMods else { continue }
            return action
        }
        return nil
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

    /// Converts CGEventFlags to the Carbon modifier mask.
    static func carbonModifiers(from flags: CGEventFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.maskCommand) { m |= UInt32(cmdKey) }
        if flags.contains(.maskShift) { m |= UInt32(shiftKey) }
        if flags.contains(.maskAlternate) { m |= UInt32(optionKey) }
        if flags.contains(.maskControl) { m |= UInt32(controlKey) }
        return m
    }
}
