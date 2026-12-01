import AppKit

// `iView --mcp` runs as a Model Context Protocol server over stdio for Claude and other clients.
if CommandLine.arguments.contains("--mcp") {
    MainActor.assumeIsolated { MCPServer.runStdio() }
    exit(0)
}

// A menu-bar-only (LSUIElement) app: no Dock icon, no Cmd-Tab entry.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
