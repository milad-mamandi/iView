import AppKit
import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case permission(Error)
    case noDisplay
    var errorDescription: String? {
        switch self {
        case .permission:
            "Screen capture isn't allowed. Turn on iView in System Settings → Privacy & Security → Screen & System Audio Recording, then try again."
        case .noDisplay: "No display found to capture."
        }
    }
}

/// Screenshots for vision answers. iView's own windows are excluded from every capture,
/// and images live only in memory.
enum ScreenCapture {
    struct DisplayInfo: Identifiable, Hashable {
        var id: CGDirectDisplayID
        var name: String
    }

    static func displays() async -> [DisplayInfo] {
        guard let content = try? await SCShareableContent.current else { return [] }
        return content.displays.map { d in
            let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID }
            return DisplayInfo(id: d.displayID, name: "\(screen?.localizedName ?? "Display") (\(d.width)×\(d.height))")
        }
    }

    /// Captures one display. `preferred` nil means the display the overlay is on.
    @MainActor
    static func capture(preferred: CGDirectDisplayID?, overlayFrame: NSRect?) async throws -> LLMImage {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch {
            throw ScreenCaptureError.permission(error)
        }
        let target = preferred ?? overlayDisplay(overlayFrame) ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == target }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplay
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(CGFloat(display.width) * scale)
        config.height = Int(CGFloat(display.height) * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return encode(image)
    }

    private static func overlayDisplay(_ frame: NSRect?) -> CGDirectDisplayID? {
        guard let frame else { return nil }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Downscales to at most 2000 px on the long edge (plenty for code) and encodes as JPEG.
    static func encode(_ image: CGImage, maxEdge: CGFloat = 2000) -> LLMImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let factor = min(1, maxEdge / max(w, h))
        var cg = image
        if factor < 1, let ctx = CGContext(data: nil, width: Int(w * factor), height: Int(h * factor), bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w * factor, height: h * factor))
            cg = ctx.makeImage() ?? image
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) ?? Data()
        return LLMImage(data: data, mediaType: "image/jpeg")
    }
}

/// What to do with the captured screen.
enum ScreenTask: String, CaseIterable, Identifiable {
    case analyze, solve, explain, debug, optimize, hint
    var id: String { rawValue }
    var label: String {
        switch self {
        case .analyze: "Analyze"
        case .solve: "Solve"
        case .explain: "Explain"
        case .debug: "Debug my code"
        case .optimize: "Optimize"
        case .hint: "Next hint"
        }
    }

    var instruction: String {
        switch self {
        case .analyze:
            return """
            Work out what is on the screen and respond accordingly:
            - a coding problem: follow the Coding playbook (Clarify, Approach, Code, Complexity, Edge cases & tests, Talk track);
            - a multiple-choice or short-answer quiz: correct answer(s) first in bold, then a one-line reason each;
            - code with an error or failing test: the bug, the fix as a code block, and what to say;
            - a system design diagram or whiteboard: what's there, gaps, and the next things to add or say;
            - anything else: explain it and tell me what to say.
            Start with one line naming what you see, e.g. "**LeetCode 146 · LRU Cache**".
            """
        case .solve:
            return "Solve the problem on screen completely using the Coding playbook. If code is already written in the editor, build on it and keep its function signature."
        case .explain:
            return "Explain the problem or code on screen as I'd explain it aloud to the interviewer: what it asks, the key insight, and how the solution works, step by step. Keep code to the minimum."
        case .debug:
            return "Find the bugs in the code on screen (including any error output or failing tests visible). Give **Bug** (what and where), **Fix** (the corrected code block, keeping my structure), and **What to say** (two lines narrating the fix)."
        case .optimize:
            return "Improve the solution on screen: current complexity, the better approach, optimized code in a code block, new complexity, and two lines to say when proposing the optimization."
        case .hint:
            return "Give only the next small hint toward solving what's on screen, as a question I can think through aloud. No full solution, under 40 words."
        }
    }
}
