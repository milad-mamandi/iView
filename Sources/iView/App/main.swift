import AppKit

// Model calls made outside a session are logged for cost totals (Cost/UsageLog.swift).
// Turned on for every mode of the binary: the app, the CLI and the MCP server. Tests leave it off.
UsageLog.shared = UsageLog()

// `iView --mcp` runs as a Model Context Protocol server over stdio for Claude and other clients.
if CommandLine.arguments.contains("--mcp") {
    MainActor.assumeIsolated { MCPServer.runStdio() }
    exit(0)
}

// `iView --replay …` / `iView --eval …` / `iView --costs`: tuning and cost tools (see Sources/iView/Tuning/CLI.swift).
if ["--replay", "--eval", "--costs"].contains(where: CommandLine.arguments.contains) {
    exit(CLI.run(Array(CommandLine.arguments.dropFirst())))
}

// A menu-bar-only (LSUIElement) app: no Dock icon, no Cmd-Tab entry.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
