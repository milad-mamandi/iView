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
        let encoded = try ScreenCapture.encode(image)
        #expect(encoded.mediaType == "image/jpeg")
        #expect(Array(encoded.data.prefix(2)) == [0xFF, 0xD8])
        let rep = try #require(NSBitmapImageRep(data: encoded.data))
        #expect(rep.pixelsWide == 2000)
        #expect(rep.pixelsHigh == 500)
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

        let skinny = try ScreenCapture.encode(try makeImage(5000, 1))
        let skinnyRep = try #require(NSBitmapImageRep(data: skinny.data))
        #expect(skinnyRep.pixelsWide == 2000 && skinnyRep.pixelsHigh == 1)
    }

    @Test func everyTaskHasInstructions() {
        for t in ScreenTask.allCases { #expect(!t.instruction.isEmpty) }
    }
}
