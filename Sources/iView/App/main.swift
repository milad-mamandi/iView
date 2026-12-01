import AppKit

// A menu-bar-only (LSUIElement) app: no Dock icon, no Cmd-Tab entry.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
