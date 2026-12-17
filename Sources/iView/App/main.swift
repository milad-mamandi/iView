import AppKit

// Model calls made outside a session are logged for cost totals (Cost/UsageLog.swift).
// Turned on for every mode of the binary: the app, the CLI and the MCP server. Tests leave it off.
UsageLog.shared = UsageLog()

// Keys saved by earlier versions move from the Keychain to secrets.json once, whichever mode runs first
// (skip headless MCP, offline diagnostic/cost, and fake-LLM runs so they never trigger Keychain prompts).
let skipKeychainImport = ["--mcp", "--costs", "--extract", "--audio-check", "--import-transcript"]
    .contains(where: CommandLine.arguments.contains)
    || ProcessInfo.processInfo.environment["IVIEW_FAKE_LLM"] == "1"
if !skipKeychainImport {
    Secrets.importFromKeychainOnce()
}

func finishAndExit(_ code: Int32) -> Never {
    UsageLog.shared?.flush()
    Log.flush()
    exit(code)
}

// `iView --mcp` runs as a Model Context Protocol server over stdio for Claude and other clients.
if CommandLine.arguments.contains("--mcp") {
    MainActor.assumeIsolated { MCPServer.runStdio() }
    finishAndExit(0)
}

// `iView --replay …` / `--eval …` / `--costs` / `--import-transcript …`: tuning and cost tools (see Sources/iView/Tuning/CLI.swift).
if ["--replay", "--eval", "--costs", "--import-transcript"].contains(where: CommandLine.arguments.contains) {
    finishAndExit(CLI.run(Array(CommandLine.arguments.dropFirst())))
}

// `iView --extract <file>…`: what importing a resume gives (Sources/iView/Tuning/Diagnostics.swift).
if let i = CommandLine.arguments.firstIndex(of: "--extract") {
    let rest = CommandLine.arguments.dropFirst(i + 1)
    finishAndExit(Diagnostics.extract(rest.filter { $0 != "--full" }, full: rest.contains("--full")))
}

// `iView --audio-check [--play] [seconds]`: what the microphone and system audio tap deliver.
if let i = CommandLine.arguments.firstIndex(of: "--audio-check") {
    let rest = CommandLine.arguments.dropFirst(i + 1)
    let seconds = rest.compactMap(Double.init).first ?? 4
    finishAndExit(Diagnostics.audioCheck(seconds: seconds, play: rest.contains("--play")))
}

// A menu-bar-only (LSUIElement) app: no Dock icon, no Cmd-Tab entry.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
