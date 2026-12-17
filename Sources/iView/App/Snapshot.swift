import AppKit
import SwiftUI

/// Dev tool: `IVIEW_SNAPSHOT_DIR=<dir>` renders iView's own windows to PNGs and quits.
/// Rendering the views directly needs no Screen Recording permission, so agents and
/// scripts can check UI changes without seeing the screen. Window blur (the overlay's HUD
/// material) isn't drawn by this path, so the overlay is captured over a dark backdrop.
/// Use it with `IVIEW_FAKE_LLM=1 IVIEW_NO_AUDIO=1 IVIEW_DATA_DIR=<tmp>`; see docs/development.md.
@MainActor
enum Snapshot {
    static let directory: URL? = ProcessInfo.processInfo.environment["IVIEW_SNAPSHOT_DIR"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    static func run(state: AppState, windows: WindowManager, overlay: NSWindow, statusMenu: NSMenu) {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            await settle()
            capture(overlay, "overlay-empty", backdrop: true)

            // Sample data, only into a scratch data folder.
            let scratch = ProcessInfo.processInfo.environment["IVIEW_DATA_DIR"] != nil
            if scratch {
                // Exercise the same menu actions as a single selection, starting as an
                // accessory each time. A missing snapshot identifies a focus regression.
                for (title, name) in [("Settings…", "settings"), ("Profiles & Prep…", "profiles"),
                                      ("Session History…", "history"), ("Mock Interview…", "mock")] {
                    let item = statusMenu.indexOfItem(withTitle: title)
                    guard item >= 0 else { continue }
                    statusMenu.performActionForItem(at: item)
                    await settle()
                    let window: NSWindow? = switch name {
                    case "settings": windows.settingsWindow
                    case "profiles": windows.profilesWindow
                    case "history": windows.historyWindow
                    default: windows.mockWindow
                    }
                    if let window, window.isVisible && window.isKeyWindow { capture(window, "menu-\(name)") }
                    window?.close()
                    await settle()
                }
                var p = state.profiles.add()
                p.name = "Jane Doe"
                p.targetRole = "Senior iOS Engineer"
                p.company = "Globex"
                state.profiles.update(p)
                state.settings.activeProfileID = p.id
                state.startSession()
                await settle()
                capture(overlay, "overlay-local-facts", backdrop: true)
                state.overlayPage = .introduction
                state.transcript.apply(.interim("looking forward to talking"), from: .me)
                await settle()
                capture(overlay, "overlay-introduction", backdrop: true)
                state.projects = [
                    ProjectContext(
                        name: "ledger-api",
                        rootPath: "/tmp/ledger-api",
                        tree: "README.md\nSources/Server.swift",
                        overview: "### File structure\nREADME.md\nSources/Server.swift",
                        files: [ProjectFile(path: "README.md", text: "# Ledger API")],
                        totalFilesScanned: 2,
                        skippedFiles: 0
                    )
                ]
            }
            state.copilot.ask("Tell me about a time you disagreed with a teammate.")
            try? await Task.sleep(for: .seconds(3))
            state.copilot.ask("How would you design a rate limiter?")
            try? await Task.sleep(for: .seconds(3))
            capture(overlay, "overlay-answer", backdrop: true)
            let frame = overlay.frame
            overlay.setFrame(NSRect(origin: frame.origin, size: overlay.minSize), display: true)
            await settle()
            capture(overlay, "overlay-narrow", backdrop: true)
            overlay.setFrame(frame, display: true)
            await settle()
            if scratch {
                state.stopSession()
                try? await Task.sleep(for: .seconds(2))
            }

            for pane in SettingsPane.allCases {
                windows.showSettings(pane)
                await settle()
                if let w = windows.settingsWindow { capture(w, "settings-\(pane.rawValue)") }
            }
            windows.showProfiles()
            await settle()
            if let w = windows.profilesWindow { capture(w, "profiles") }
            // Screens that take a click to reach: each profile section, the new-profile sheet.
            if let id = state.settings.activeProfileID {
                for section in ProfileSection.allCases {
                    await render("profile-\(section.rawValue)", NSSize(width: 760, height: 640),
                                 ProfileEditor(id: id, section: section).environment(state))
                }
            }
            await render("new-profile", NSSize(width: 560, height: 560), QuickProfileSheet(onCreate: { _ in }).environment(state))
            // Typed text over the same words as a placeholder: the two lines should coincide.
            await render("text-area", NSSize(width: 420, height: 200), VStack(spacing: 12) {
                TextArea(text: .constant("Paste the job description"), minHeight: 50)
                TextArea(text: .constant(""), placeholder: "Paste the job description", minHeight: 50)
            }.padding())
            if let sampleDiagram = ArchDiagram.parse("""
            (Client) -> <API Gateway> -> [Rate Limiter Service | < 50ms] -> ((Redis))
            [Rate Limiter Service] --> {{Audit Queue}} --> [(Postgres)]
            """) {
                await render("diagram-card", NSSize(width: 780, height: 280),
                             DiagramBlock(diagram: sampleDiagram)
                                .padding(14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(white: 0.13))
                                .environment(\.colorScheme, .dark)
                                .foregroundStyle(OV.text))
            }
            windows.showHistory()
            await settle()
            if let w = windows.historyWindow { capture(w, "history") }
            NSApp.terminate(nil)
        }
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(700)) }

    /// Shows a view in a throwaway window (no saved frame), captures it and closes it.
    private static func render(_ name: String, _ size: NSSize, _ view: some View) async {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        applyStealth(window)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(size)
        window.orderFront(nil)
        await settle()
        capture(window, name)
        window.close()
    }

    /// Draws the whole window (title bar and toolbar included) into a PNG.
    static func capture(_ window: NSWindow, _ name: String, backdrop: Bool = false) {
        guard let directory, let view = window.contentView?.superview ?? window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        var image = rep
        if backdrop, let composed = composeOnBackdrop(rep) { image = composed }
        let url = directory.appendingPathComponent("\(name).png")
        try? image.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func composeOnBackdrop(_ rep: NSBitmapImageRep) -> NSBitmapImageRep? {
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        out.size = rep.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSColor(white: 0.13, alpha: 1).setFill()
        NSRect(origin: .zero, size: rep.size).fill()
        rep.draw(in: NSRect(origin: .zero, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1,
                 respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return out
    }
}
