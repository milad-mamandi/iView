import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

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

struct ScreenRegion: Equatable, Sendable {
    var displayID: CGDirectDisplayID
    /// Display-local, top-left-origin points (as `SCStreamConfiguration.sourceRect` expects).
    var rect: CGRect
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

    /// Converts an AppKit global screen-coordinate rect into display-local top-left-origin points,
    /// clamped to `screenFrame` and returning `nil` if smaller than `minSize`.
    static func displayLocalRect(for globalRect: CGRect, on screenFrame: CGRect, minSize: CGFloat = 16) -> CGRect? {
        let local = CGRect(
            x: globalRect.minX - screenFrame.minX,
            y: screenFrame.maxY - globalRect.maxY,
            width: globalRect.width,
            height: globalRect.height
        )
        let bounds = CGRect(origin: .zero, size: screenFrame.size)
        let clamped = local.intersection(bounds)
        guard !clamped.isNull, clamped.width >= minSize, clamped.height >= minSize else { return nil }
        return clamped
    }

    /// Captures one display or a selected `ScreenRegion`. `preferred` nil means the display the overlay is on.
    @MainActor
    static func capture(
        preferred: CGDirectDisplayID?,
        overlayFrame: NSRect?,
        region: ScreenRegion? = nil,
        quality: ScreenshotQuality = .balanced
    ) async throws -> LLMImage {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch {
            throw ScreenCaptureError.permission(error)
        }
        let display: SCDisplay
        if let region {
            guard let matched = content.displays.first(where: { $0.displayID == region.displayID }) else {
                throw ScreenCaptureError.noDisplay
            }
            display = matched
        } else {
            let target = preferred ?? overlayDisplay(overlayFrame) ?? CGMainDisplayID()
            guard let matched = content.displays.first(where: { $0.displayID == target }) ?? content.displays.first else {
                throw ScreenCaptureError.noDisplay
            }
            display = matched
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let rawW: CGFloat
        let rawH: CGFloat
        if let region {
            config.sourceRect = region.rect
            rawW = region.rect.width * scale
            rawH = region.rect.height * scale
        } else {
            rawW = CGFloat(display.width) * scale
            rawH = CGFloat(display.height) * scale
        }
        let factor = min(1, quality.maxEdge / max(1, max(rawW, rawH)))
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
            try ScreenCapture.encode(image, quality: quality)
        }.value
    }

    private static func overlayDisplay(_ frame: NSRect?) -> CGDirectDisplayID? {
        guard let frame else { return nil }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Downscales to `quality.maxEdge` (or explicit `maxEdge`), converts to sRGB (stripping wide-gamut ICC bloat),
    /// and encodes as adaptive JPEG targeting `quality.targetMaxBytes`.
    static func encode(_ image: CGImage, quality: ScreenshotQuality = .balanced, maxEdge: CGFloat? = nil) throws -> LLMImage {
        let effectiveMaxEdge = maxEdge ?? quality.maxEdge
        guard image.width > 0, image.height > 0, effectiveMaxEdge > 0 else { throw ScreenCaptureError.encodeFailed }
        var cg = resizeToSRGB(image, maxEdge: effectiveMaxEdge)
        var q = quality.initialQuality
        guard var data = jpegData(cg, quality: q) else { throw ScreenCaptureError.encodeFailed }
        while data.count > quality.targetMaxBytes, q > 0.55 {
            q = max(0.55, q - 0.10)
            if let next = jpegData(cg, quality: q) { data = next } else { break }
        }
        if maxEdge == nil, data.count > quality.targetMaxBytes * 3 / 2, max(cg.width, cg.height) > 1280 {
            cg = resizeToSRGB(cg, maxEdge: 1280)
            if let smaller = jpegData(cg, quality: 0.65) { data = smaller }
        }
        return LLMImage(data: data, mediaType: "image/jpeg")
    }

    private static func resizeToSRGB(_ image: CGImage, maxEdge: CGFloat) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let factor = min(1, maxEdge / max(w, h))
        let tw = max(1, Int((w * factor).rounded()))
        let th = max(1, Int((h * factor).rounded()))
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage() ?? image
    }

    private static func jpegData(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationOptimizeColorForSharing: true,
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length > 0 else { return nil }
        return data as Data
    }
}

/// What to do with the captured screen.
enum ScreenTask: String, CaseIterable, Identifiable {
    case analyze, prompt, solve, explain, debug, optimize, design, hint
    var id: String { rawValue }
    var label: String {
        switch self {
        case .analyze: "Analyze"
        case .prompt: "Next prompt"
        case .solve: "Solve"
        case .explain: "Explain"
        case .debug: "Debug my code"
        case .optimize: "Optimize"
        case .design: "Architecture / Draw"
        case .hint: "Next hint"
        }
    }

    var defaultMode: InterviewMode {
        switch self {
        case .prompt: .aiCoding
        case .solve, .optimize: .coding
        case .debug: .debugging
        case .design: .systemDesign
        case .analyze, .explain, .hint: .general
        }
    }

    var budgetOverride: RequestBudget? {
        switch self {
        case .hint: RequestBudget(effort: .low, maxTokens: 1_500)
        case .prompt: RequestBudget(effort: .low, maxTokens: 2_000)
        case .design: RequestBudget(effort: .low, maxTokens: 4_000)
        default: nil
        }
    }

    /// Only `.solve` delegates its section structure to the mode playbook; all other screen tasks define their own layout.
    var usesModePlaybook: Bool { self == .solve }

    var instruction: String {
        switch self {
        case .analyze:
            return """
            Work out what is on the screen and respond accordingly:
            - a coding problem: follow the Coding playbook (Clarify, Approach, Code, Complexity, Edge cases & tests, Talk track) and preserve any starter signature visible on screen;
            - an AI coding agent or IDE chat session (Codex, Claude Code, Cursor, Windsurf, Copilot): name what is running or just finished, give **Next prompt** (one tight, copyable prompt inside a fenced ```prompt block for the immediate next slice — never just narrate what you "would" ask), **Parallel / pace** (if a prompt is running slowly or took minutes, suggest opening a second thread/tab for an independent component or switching to a faster model; call out time-wasters like cosmetic refactors), **Diff checks** (2–3 concrete things to verify in the generated code/tests), and **Talk track** (2–3 short first-person lines to say aloud);
            - a multiple-choice or short-answer quiz: correct answer(s) first in bold, then a one-line reason each;
            - code with an error, failing test, or under PR/AI-code review: root cause or issues (correctness/security first), minimal fix as a code block, and what to say;
            - a system design diagram, architecture prompt, or whiteboard: name what is already drawn, list gaps or missing bottlenecks, emit a compact ```diagram block (\(ArchDiagram.promptGrammar)), and give **Draw next** (3–5 short shapes/arrows to sketch next on the whiteboard) plus what to say;
            - anything else: explain it and tell me what to say.
            Start with one line naming what you see, e.g. "**LeetCode 146 · LRU Cache**" or "**Excalidraw · Rate Limiter Diagram**".
            """
        case .prompt:
            return """
            Look at the AI coding tool, terminal, or editor on screen and guide the immediate next step fast:
            Start with one line naming the current state (e.g. "**Codex · Auth scaffold done, 28 tests passing**").
            **Next prompt**: one tight, scoped, ready-to-paste prompt inside a fenced ```prompt block for the next highest-value slice (keep it fast and focused; skip cosmetic cleanups).
            **Parallel / pace**: one short tactical tip (e.g. start a second chat for another component while a slow prompt runs, or switch to a faster model).
            **Diff checks**: two quick things to verify on screen before moving on.
            **Talk track**: two or three short first-person lines to say aloud right now.
            """
        case .solve:
            return "Solve the problem on screen completely using the Coding playbook. If code is already written in the editor, build on it and keep its function signature."
        case .explain:
            return "Explain the problem, code, or diagram on screen as I'd explain it aloud to the interviewer: what it asks, the key insight, and how the solution works, step by step. Keep code to the minimum."
        case .debug:
            return "Find the bugs in the code on screen (including any error output or failing tests visible). Give **Bug** (likely root cause and where), **Fix** (minimal corrected code block, keeping existing structure), **Prevent** (one regression test or check), and **What to say** (two lines narrating the hypothesis and fix)."
        case .optimize:
            return "Improve the solution on screen: current complexity, the better approach, optimized code in a code block, new complexity, and two lines to say when proposing the optimization."
        case .design:
            return """
            Look at the whiteboard or system-design prompt on screen and help me draw and narrate the architecture fast:
            **Already drawn**: one line on what's currently on the canvas (or "Blank canvas" if empty).
            **Missing / gaps**: top 2–3 missing components, bottlenecks, or failure modes.
            **Diagram**: one compact ```diagram block (6–12 edges) using exact shape tokens (\(ArchDiagram.promptGrammar)).
            **Draw next**: 3–5 numbered cues telling me the exact shapes and arrows to draw next on the whiteboard.
            **Talk track**: 3–4 short first-person lines to say while drawing.
            """
        case .hint:
            return "Give only the next small hint toward solving what's on screen, as a question I can think through aloud. No full solution, under 40 words."
        }
    }
}
