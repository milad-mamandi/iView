import AppKit

enum ScreenCaptureMode: String {
    case full, region, lastRegion, queueOnly
}

/// Stealth self-test and screen analysis.
extension AppState {
    // MARK: Stealth

    func runStealthCheck() {
        guard !stealthChecking, let overlay = windows?.overlay else { return }
        stealthChecking = true
        Task {
            let result = await StealthCheck.run(overlay: overlay) { !self.overlayHidden }
            stealth = result
            stealthChecking = false
            if result == .visible {
                show(.error, "Warning: the overlay is visible to screen capture on this Mac. Don't share this screen, or share a single window instead.")
            }
        }
    }

    // MARK: Screen analysis


    func captureScreen() async throws -> LLMImage {
        try await ScreenCapture.capture(preferred: settings.captureDisplayID, overlayFrame: windows?.overlay?.frame)
    }

    func queueScreenshot(region: Bool = false) async {
        guard !capturing else { return }
        guard queuedShots.count < Self.maxScreenshots else {
            show(.warning, "Up to \(Self.maxScreenshots) screenshots per analysis. Analyze or clear the queue.")
            return
        }
        capturing = true
        defer { capturing = false }
        do {
            let shot = try await captureScreen()
            guard queuedShots.count < Self.maxScreenshots else {
                show(.warning, "Up to \(Self.maxScreenshots) screenshots per analysis. Analyze or clear the queue.")
                return
            }
            queuedShots.append(shot)
            let shortcut = settings.hotkeyDisplay(.analyzeScreen)
            show(.info, "Screenshot \(queuedShots.count) added. Press \(shortcut.isEmpty ? "Analyze" : shortcut) when ready.")
        } catch { show(.error, error.localizedDescription) }
    }

    /// Captures the screen now, adds any queued shots, and asks the vision model.
    func analyzeScreen(_ task: ScreenTask, captureMode: ScreenCaptureMode = .full) {
        guard !capturing else { return }
        capturing = true
        Task {
            defer { capturing = false }
            do {
                // At most `maxScreenshots` per analysis: a full queue is sent as is, without a new capture.
                let extra: LLMImage? = queuedShots.count >= Self.maxScreenshots ? nil : try await captureScreen()
                let images = queuedShots + (extra.map { [$0] } ?? [])
                queuedShots = []
                copilot.startAnswer(question: "Screen · \(task.label)\(images.count > 1 ? " (\(images.count) screenshots)" : "")",
                                    mode: copilot.modeLock ?? .coding, isFollowUp: false, kind: .screen,
                                    images: images, extra: task.instruction, trigger: .screen)
            } catch { show(.error, error.localizedDescription) }
        }
    }
}
