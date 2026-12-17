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
            if result == .hidden || result == .visible { stealthCheckedThisLaunch = true }
            stealthChecking = false
            if result == .visible {
                show(.error, "Warning: the overlay is visible to screen capture on this Mac. Don't share this screen, or share a single window instead.")
            }
        }
    }

    // MARK: Screen analysis


    func captureScreen(region: ScreenRegion? = nil) async throws -> LLMImage {
        try await ScreenCapture.capture(
            preferred: settings.captureDisplayID,
            overlayFrame: windows?.overlay?.frame,
            region: region,
            quality: settings.screenshotQuality
        )
    }

    private func pickAndRememberRegion() async -> ScreenRegion? {
        guard let picked = await RegionSelector.select() else { return nil }
        lastCaptureRegion = picked
        return picked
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
            let selectedRegion: ScreenRegion?
            if region {
                guard let picked = await pickAndRememberRegion() else { return }
                selectedRegion = picked
            } else {
                selectedRegion = nil
            }
            let shot = try await captureScreen(region: selectedRegion)
            guard queuedShots.count < Self.maxScreenshots else {
                show(.warning, "Up to \(Self.maxScreenshots) screenshots per analysis. Analyze or clear the queue.")
                return
            }
            queuedShots.append(shot)
            if region { queuedHasRegion = true }
            Trace.log(TraceType.uiAction, [
                "action": "queueScreenshot",
                "region": .bool(region),
                "bytes": .n(shot.data.count),
            ])
            let kb = max(1, (shot.data.count + 512) / 1024)
            let kindLabel = region ? "Area screenshot" : "Screenshot"
            let queueKey = settings.hotkeyDisplay(.analyzeQueue)
            let secondaryKey = settings.hotkeyDisplay(region ? .addRegionScreenshot : .analyzeScreen)
            let actionHint: String
            if region {
                if !queueKey.isEmpty && !secondaryKey.isEmpty {
                    actionHint = "Press \(queueKey) to analyze queue only, or \(secondaryKey) to add another area."
                } else if !queueKey.isEmpty {
                    actionHint = "Press \(queueKey) to analyze queue only."
                } else {
                    actionHint = "Use Screen → Analyze Queue Only when ready."
                }
            } else {
                if !queueKey.isEmpty && !secondaryKey.isEmpty {
                    actionHint = "Press \(queueKey) to analyze queue only, or \(secondaryKey) to capture & analyze."
                } else if !secondaryKey.isEmpty {
                    actionHint = "Press \(secondaryKey) when ready."
                } else {
                    actionHint = "Use Screen → Analyze Queue Only when ready."
                }
            }
            show(.info, "\(kindLabel) \(queuedShots.count) added (\(kb) KB). \(actionHint)")
        } catch { show(.error, error.localizedDescription) }
    }

    /// Captures the screen now (full, partial region, last region, or queue-only), adds any queued shots, and asks the vision model.
    func analyzeScreen(_ task: ScreenTask, captureMode: ScreenCaptureMode = .full) {
        guard !capturing else { return }
        if captureMode == .queueOnly && queuedShots.isEmpty {
            show(.info, "No queued screenshots to analyze.")
            return
        }
        capturing = true
        Task {
            defer { capturing = false }
            do {
                let extra: LLMImage?
                if captureMode == .queueOnly || queuedShots.count >= Self.maxScreenshots {
                    extra = nil
                } else {
                    let selectedRegion: ScreenRegion?
                    switch captureMode {
                    case .full, .queueOnly:
                        selectedRegion = nil
                    case .region:
                        guard let picked = await pickAndRememberRegion() else { return }
                        selectedRegion = picked
                    case .lastRegion:
                        if let last = lastCaptureRegion {
                            selectedRegion = last
                        } else {
                            guard let picked = await pickAndRememberRegion() else { return }
                            selectedRegion = picked
                        }
                    }
                    extra = try await captureScreen(region: selectedRegion)
                }
                let images = queuedShots + (extra.map { [$0] } ?? [])
                guard !images.isEmpty else { return }
                let hadQueuedRegion = queuedHasRegion
                clearQueuedShots()
                let totalBytes = images.reduce(0) { $0 + $1.data.count }
                Trace.log(TraceType.uiAction, [
                    "action": "analyzeScreen",
                    "task": .string(task.rawValue),
                    "captureMode": .string(captureMode.rawValue),
                    "images": .n(images.count),
                    "bytes": .n(totalBytes),
                ])
                let capturedRegionNow = extra != nil && (captureMode == .region || captureMode == .lastRegion)
                let usedRegion = capturedRegionNow || (extra == nil && hadQueuedRegion)
                copilot.startAnswer(question: "Screen · \(task.label)\(images.count > 1 ? " (\(images.count) screenshots)" : "")",
                                    mode: copilot.modeLock ?? task.defaultMode, isFollowUp: false, kind: .screen,
                                    images: images, extra: task.instruction, trigger: .screen,
                                    budgetOverride: task.budgetOverride, includeModePlaybook: task.usesModePlaybook,
                                    screenWasRegion: usedRegion)
            } catch { show(.error, error.localizedDescription) }
        }
    }
}
