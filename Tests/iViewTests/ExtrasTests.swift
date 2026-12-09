import Testing
import Foundation
import CoreGraphics
@testable import iView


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

extension DataFolderTests {
@MainActor @Suite struct MockLifecycleTests {
    @Test func endClearsActiveAndCurrentQuestion() {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero, responder: { _, _ in "Question?" })
        app.transcriber.audioEnabled = false
        let mock = MockInterviewer(app: app)
        mock.start(.init(stage: .general, questionCount: 3, speak: false, showHints: false))
        #expect(mock.active && app.isRunning)
        mock.end()
        #expect(!mock.active && !mock.speaking && mock.currentQuestion.isEmpty && !app.isRunning)
    }
}
}
