import AppKit
import SwiftUI

/// The floating copilot window.
/// - `sharingType = .none` keeps it out of screen shares, screenshots and recordings.
/// - `.nonactivatingPanel` means clicking it never steals focus from the call or the coding editor.
/// - It floats above full-screen apps on every Space and has no Dock or Cmd-Tab presence.
/// Set IVIEW_DEBUG_VISIBLE=1 to make windows capturable (for screenshots and demos only).
let debugVisibleToCapture = ProcessInfo.processInfo.environment["IVIEW_DEBUG_VISIBLE"] == "1"

@MainActor
func applyStealth(_ window: NSWindow) {
    window.sharingType = debugVisibleToCapture ? .readOnly : .none
}

final class OverlayPanel: NSPanel {
    init<Content: View>(rootView: Content) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 540, height: 460),
                   styleMask: [.titled, .nonactivatingPanel, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        applyStealth(self)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        [.closeButton, .miniaturizeButton, .zoomButton].forEach { standardWindowButton($0)?.isHidden = true }

        let minimum = NSSize(width: 400, height: 180)
        let host = NSHostingView(rootView: rootView.frame(minWidth: minimum.width, minHeight: minimum.height))
        host.sizingOptions = [.minSize]
        host.wantsLayer = true
        host.layer?.cornerRadius = OV.panelRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        contentView = host
        minSize = minimum

        setFrameAutosaveName("iViewOverlay")
        if !setFrameUsingName("iViewOverlay"), let screen = NSScreen.main {
            let f = screen.visibleFrame
            setFrameOrigin(NSPoint(x: f.maxX - frame.width - 24, y: f.maxY - frame.height - 24))
        }
    }

    var onAdjustFontSize: ((Double) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var clickThrough: Bool {
        get { ignoresMouseEvents }
        set { ignoresMouseEvents = newValue }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        if UInt32(event.keyCode) == KeyCombo.escapeKeyCode, firstResponder is NSTextView {
            makeFirstResponder(nil)
            return true
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let chars = event.charactersIgnoringModifiers?.lowercased() {
            if mods == .command {
                switch chars {
                case "c": if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                case "v": if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                case "x": if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                case "a": if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
                case "z": if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
                case "=", "+": onAdjustFontSize?(1.0); return true
                case "-": onAdjustFontSize?(-1.0); return true
                default: break
                }
            } else if mods == [.command, .shift] {
                switch chars {
                case "z": if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
                case "+", "=": onAdjustFontSize?(1.0); return true
                default: break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        applyStealth(sheetWindow)
        super.beginSheet(sheetWindow, completionHandler: handler)
    }

    override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        applyStealth(childWin)
        super.addChildWindow(childWin, ordered: place)
    }
}

/// Regular windows (settings, profiles, history) are also hidden from screen sharing.
final class AppWindow: NSWindow {
    convenience init<Content: View>(title: String, size: NSSize, rootView: Content) {
        self.init(contentRect: NSRect(origin: .zero, size: size),
                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                  backing: .buffered, defer: false)
        self.title = title
        applyStealth(self)
        isReleasedWhenClosed = false
        contentViewController = NSHostingController(rootView: rootView)
        setContentSize(size)
        center()
        setFrameAutosaveName("iView-\(title)")
    }

    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        applyStealth(sheetWindow)
        super.beginSheet(sheetWindow, completionHandler: handler)
    }

    override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        applyStealth(childWin)
        super.addChildWindow(childWin, ordered: place)
    }
}
