import Testing
import AppKit
@testable import iView

@Suite struct ScreenTests {
    @Test func encodesAndDownscalesToJPEG() throws {
        let ctx = try #require(CGContext(data: nil, width: 4000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4000, height: 1000))
        let image = try #require(ctx.makeImage())

        let high = try ScreenCapture.encode(image, quality: .high)
        #expect(high.mediaType == "image/jpeg")
        #expect(Array(high.data.prefix(2)) == [0xFF, 0xD8])
        let highRep = try #require(NSBitmapImageRep(data: high.data))
        #expect(highRep.pixelsWide == 2000 && highRep.pixelsHigh == 500)

        let balanced = try ScreenCapture.encode(image, quality: .balanced)
        let balancedRep = try #require(NSBitmapImageRep(data: balanced.data))
        #expect(balancedRep.pixelsWide == 1568 && balancedRep.pixelsHigh == 392)

        let fast = try ScreenCapture.encode(image, quality: .fast)
        let fastRep = try #require(NSBitmapImageRep(data: fast.data))
        #expect(fastRep.pixelsWide == 1280 && fastRep.pixelsHigh == 320)
    }

    @Test func adaptiveCompressionShrinksHighEntropyScreenshots() throws {
        let width = 2560, height = 1600
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt64 = 0x1234_5678_9ABC_DEF0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            pixels[i] = UInt8((seed >> 16) & 0xFF)
            pixels[i + 1] = UInt8((seed >> 24) & 0xFF)
            pixels[i + 2] = UInt8((seed >> 32) & 0xFF)
            pixels[i + 3] = 255
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))

        let high = try ScreenCapture.encode(image, quality: .high)
        let balanced = try ScreenCapture.encode(image, quality: .balanced)
        let fast = try ScreenCapture.encode(image, quality: .fast)

        #expect(fast.data.count < balanced.data.count)
        #expect(balanced.data.count < high.data.count)
        let fastRep = try #require(NSBitmapImageRep(data: fast.data))
        #expect(fastRep.pixelsWide == 1280 && fastRep.pixelsHigh == 800)
    }

    @Test func keepsSmallAndExtremeAspectImagesValid() throws {
        func makeImage(_ w: Int, _ h: Int) throws -> CGImage {
            let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            return try #require(ctx.makeImage())
        }
        let small = try ScreenCapture.encode(try makeImage(320, 240))
        let smallRep = try #require(NSBitmapImageRep(data: small.data))
        #expect(smallRep.pixelsWide == 320 && smallRep.pixelsHigh == 240)

        let skinny = try ScreenCapture.encode(try makeImage(5000, 1), maxEdge: 2000)
        let skinnyRep = try #require(NSBitmapImageRep(data: skinny.data))
        #expect(skinnyRep.pixelsWide == 2000 && skinnyRep.pixelsHigh == 1)
    }

    @Test func displayLocalRectConvertsMultiDisplayAndClamps() {
        let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let topLeft = ScreenCapture.displayLocalRect(for: CGRect(x: 100, y: 800, width: 400, height: 200), on: primary)
        #expect(topLeft == CGRect(x: 100, y: 117, width: 400, height: 200))

        // Secondary display positioned below/left of primary (negative coordinates in AppKit).
        let secondary = CGRect(x: -1920, y: -1080, width: 1920, height: 1080)
        let localSecondary = ScreenCapture.displayLocalRect(for: CGRect(x: -1820, y: -400, width: 500, height: 300), on: secondary)
        #expect(localSecondary == CGRect(x: 100, y: 100, width: 500, height: 300))

        // Too-small accidental clicks are rejected; partial overlaps clamp to display bounds.
        #expect(ScreenCapture.displayLocalRect(for: CGRect(x: 100, y: 100, width: 8, height: 20), on: primary) == nil)
        let clamped = ScreenCapture.displayLocalRect(for: CGRect(x: 1600, y: 1000, width: 300, height: 200), on: primary)
        #expect(clamped == CGRect(x: 1600, y: 0, width: 128, height: 117))
    }

    @Test func everyTaskHasInstructions() {
        for t in ScreenTask.allCases { #expect(!t.instruction.isEmpty) }
        #expect(ScreenTask.analyze.instruction.contains("Codex") && ScreenTask.analyze.instruction.contains("```prompt"))
        #expect(ScreenTask.prompt.defaultMode == .aiCoding && ScreenTask.prompt.instruction.contains("```prompt"))
    }
}
