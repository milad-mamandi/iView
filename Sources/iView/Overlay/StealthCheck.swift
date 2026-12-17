import AppKit
import ScreenCaptureKit

/// Verifies empirically that screen capture can't see the overlay: captures the overlay's
/// region the way a screen-sharing app would (all windows included), hides the overlay,
/// captures again, and compares. Identical captures mean the overlay is invisible to capture.
enum StealthCheck {
    enum Result: Equatable {
        case hidden
        case visible
        case unavailable(String)
    }

    @MainActor
    static func run(overlay: NSWindow, shouldRestore: @MainActor () -> Bool = { true }) async -> Result {
        guard overlay.isVisible else { return .unavailable("Show the overlay to run the check.") }
        let frame = overlay.frame
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let center = NSPoint(x: frame.midX, y: frame.midY)
            let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                ?? overlay.screen
                ?? NSScreen.screens.max {
                    let a = $0.frame.intersection(frame)
                    let b = $1.frame.intersection(frame)
                    return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
                }
            guard let screen,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else {
                return .unavailable("Couldn't find the overlay's display.")
            }
            guard let clamped = ScreenCapture.displayLocalRect(for: frame, on: screen.frame, minSize: 8) else {
                return .unavailable("Move the overlay onto the display to run the check.")
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = clamped
            config.width = 128
            config.height = max(16, Int(128 * clamped.height / max(clamped.width, 1)))
            config.showsCursor = false

            let baseline = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            try? await Task.sleep(for: .milliseconds(180))
            let withOverlay = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let motion = difference(baseline, withOverlay)
            overlay.orderOut(nil)
            try? await Task.sleep(for: .milliseconds(180))
            let without = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            if shouldRestore() { overlay.orderFrontRegardless() }
            guard let without else { return .unavailable("Capture failed.") }
            return difference(withOverlay, without) < max(4.0, motion * 2.0 + 3.0) ? .hidden : .visible
        } catch {
            return .unavailable("Allow Screen & System Audio Recording for iView to run the check.")
        }
    }

    /// Mean absolute per-channel difference across RGB channels, 0…255.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        guard let pa = pixels(a), let pb = pixels(b), pa.count == pb.count, !pa.isEmpty else { return 255 }
        var sum = 0
        var channels = 0
        for i in 0..<pa.count where i % 4 != 3 {
            sum += abs(Int(pa[i]) - Int(pb[i]))
            channels += 1
        }
        return channels > 0 ? Double(sum) / Double(channels) : 255
    }

    private static func pixels(_ image: CGImage, width: Int = 64, height: Int = 64) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return data
    }
}
