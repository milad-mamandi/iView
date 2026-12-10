import AppKit
import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case permission(Error)
    case noDisplay
    case encodeFailed
    var errorDescription: String? {
        switch self {
        case .permission:
            "Screen capture isn't allowed. Turn on iView in System Settings → Privacy & Security → Screen & System Audio Recording, then try again."
        case .noDisplay: "No display found to capture."
        case .encodeFailed: "Couldn't encode the captured screen image."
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

    @MainActor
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
        let rawW = CGFloat(display.width) * scale
        let rawH = CGFloat(display.height) * scale
        let factor = min(1, 2000 / max(1, max(rawW, rawH)))
        config.width = max(1, Int((rawW * factor).rounded()))
        config.height = max(1, Int((rawH * factor).rounded()))
        config.showsCursor = false
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            let ns = error as NSError
            if ns.domain == SCStreamErrorDomain &&
                (ns.code == SCStreamError.userDeclined.rawValue || ns.code == SCStreamError.systemStoppedStream.rawValue) {
                throw ScreenCaptureError.permission(error)
            }
            throw error
        }
        return try await Task.detached(priority: .userInitiated) {
            try ScreenCapture.encode(image)
        }.value
    }

    private static func overlayDisplay(_ frame: NSRect?) -> CGDirectDisplayID? {
        guard let frame else { return nil }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Downscales to at most 2000 px on the long edge (plenty for code) and encodes as JPEG.
    static func encode(_ image: CGImage, maxEdge: CGFloat = 2000) throws -> LLMImage {
        guard image.width > 0, image.height > 0, maxEdge > 0 else { throw ScreenCaptureError.encodeFailed }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let factor = min(1, maxEdge / max(w, h))
        var cg = image
        if factor < 1 {
            let tw = max(1, Int((w * factor).rounded()))
            let th = max(1, Int((h * factor).rounded()))
            if let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
                cg = ctx.makeImage() ?? image
            }
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]), !data.isEmpty else {
            throw ScreenCaptureError.encodeFailed
        }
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
            - code with an error, failing test, or under PR/AI-code review: root cause or issues (correctness/security first), minimal fix as a code block, and what to say;
            - a system design diagram or whiteboard: what's there, gaps, and the next things to add or say;
            - anything else: explain it and tell me what to say.
            Start with one line naming what you see, e.g. "**LeetCode 146 · LRU Cache**".
            """
        case .solve:
            return "Solve the problem on screen completely using the Coding playbook. If code is already written in the editor, build on it and keep its function signature."
        case .explain:
            return "Explain the problem or code on screen as I'd explain it aloud to the interviewer: what it asks, the key insight, and how the solution works, step by step. Keep code to the minimum."
        case .debug:
            return "Find the bugs in the code on screen (including any error output or failing tests visible). Give **Bug** (likely root cause and where), **Fix** (minimal corrected code block, keeping existing structure), **Prevent** (one regression test or check), and **What to say** (two lines narrating the hypothesis and fix)."
        case .optimize:
            return "Improve the solution on screen: current complexity, the better approach, optimized code in a code block, new complexity, and two lines to say when proposing the optimization."
        case .hint:
            return "Give only the next small hint toward solving what's on screen, as a question I can think through aloud. No full solution, under 40 words."
        }
    }
}
