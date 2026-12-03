import AppKit
import SwiftUI

/// The floating copilot window.
/// - `sharingType = .none` keeps it out of screen shares, screenshots and recordings.
/// - `.nonactivatingPanel` means clicking it never steals focus from the call or the coding editor.
/// - It floats above full-screen apps on every Space and has no Dock or Cmd-Tab presence.
/// Set IVIEW_DEBUG_VISIBLE=1 to make windows capturable (for screenshots and demos only).
let debugVisibleToCapture = ProcessInfo.processInfo.environment["IVIEW_DEBUG_VISIBLE"] == "1"

final class OverlayPanel: NSPanel {
    init<Content: View>(rootView: Content) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 540, height: 460),
                   styleMask: [.titled, .nonactivatingPanel, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        sharingType = debugVisibleToCapture ? .readOnly : .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        [.closeButton, .miniaturizeButton, .zoomButton].forEach { standardWindowButton($0)?.isHidden = true }

        let minimum = NSSize(width: 400, height: 320)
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

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var clickThrough: Bool {
        get { ignoresMouseEvents }
        set { ignoresMouseEvents = newValue }
    }
}

/// Regular windows (settings, profiles, history) are also hidden from screen sharing.
final class AppWindow: NSWindow {
    convenience init<Content: View>(title: String, size: NSSize, rootView: Content) {
        self.init(contentRect: NSRect(origin: .zero, size: size),
                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                  backing: .buffered, defer: false)
        self.title = title
        sharingType = debugVisibleToCapture ? .readOnly : .none
        isReleasedWhenClosed = false
        contentViewController = NSHostingController(rootView: rootView)
        setContentSize(size)
        center()
        setFrameAutosaveName("iView-\(title)")
    }
}
