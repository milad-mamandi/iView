import Testing
import Foundation
import CoreGraphics
@testable import iView

@MainActor
@Suite(.serialized) struct PhoneServerTests {
    @Test func servesPageEventsAndActions() async throws {
        var actions: [String] = []
        let server = PhoneServer(snapshot: { ["question": "Why us?", "full": "Because ⟦reasons⟧"] },
                                 perform: { actions.append($0) })
        try server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let base = "http://127.0.0.1:8765" + server.basePath

        let (page, r1) = try await URLSession.shared.data(from: URL(string: base)!)
        #expect((r1 as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: page, as: UTF8.self).contains("EventSource"))

        let (_, r2) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8765/p/wrongtoken/")!)
        #expect((r2 as? HTTPURLResponse)?.statusCode == 404)

        var post = URLRequest(url: URL(string: base + "action/answer")!)
        post.httpMethod = "POST"
        let (_, r3) = try await URLSession.shared.data(for: post)
        #expect((r3 as? HTTPURLResponse)?.statusCode == 204)
        #expect(actions == ["answer"])

        let (bytes, _) = try await URLSession.shared.bytes(from: URL(string: base + "events")!)
        var first = ""
        for try await line in bytes.lines where line.hasPrefix("data:") { first = line; break }
        #expect(first.contains("Why us?"))
    }

    @Test func qrCodeRenders() {
        #expect(PhoneServer.qrCode(for: "http://192.168.1.2:8765/p/abc/") != nil)
    }
}

@Suite struct StealthCheckTests {
    func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        return ctx.makeImage()!
    }

    @Test func identicalCapturesMeanHidden() {
        #expect(StealthCheck.difference(solid(0.2, 0.3, 0.4), solid(0.2, 0.3, 0.4)) < 1)
        #expect(StealthCheck.difference(solid(0.2, 0.3, 0.4), solid(0.05, 0.05, 0.05)) > 20)
    }
}

@Suite struct MockTests {
    @Test @MainActor func stageMapsToMode() {
        #expect(MockInterviewer.mode(for: .systemDesign) == .systemDesign)
        #expect(MockInterviewer.mode(for: .hiringManager) == .motivation)
    }
}
