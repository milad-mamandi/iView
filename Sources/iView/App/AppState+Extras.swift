import AppKit

/// Stealth self-test, Phone Mode and screen analysis.
extension AppState {
    // MARK: Stealth

    func runStealthCheck() {
        guard !stealthChecking, let overlay = windows?.overlay else { return }
        stealthChecking = true
        Task {
            let result = await StealthCheck.run(overlay: overlay)
            stealth = result
            stealthChecking = false
            if result == .visible {
                show(.error, "Warning: the overlay is visible to screen capture on this Mac. Use Phone Mode, or don't share this screen.")
            }
        }
    }

    // MARK: Phone Mode

    func setPhoneMode(_ on: Bool) {
        if settings.phoneModeEnabled != on { settings.phoneModeEnabled = on }
        if on {
            if phone == nil {
                let server = PhoneServer(snapshot: { [weak self] in self?.phoneSnapshot() ?? [:] },
                                         perform: { [weak self] action in self?.phoneAction(action) })
                // The URL is shown only once the server really listens; a busy port turns Phone Mode off with a notice.
                server.onReady = { [weak self, weak server] in self?.phoneURL = server?.url }
                server.onFailure = { [weak self] reason in
                    guard let self else { return }
                    phoneURL = nil
                    settings.phoneModeEnabled = false
                    show(.error, "Phone Mode stopped: \(reason). Is another app using port 8765?")
                }
                phone = server
            }
            do { try phone?.start() } catch {
                show(.error, "Phone Mode couldn't start: \(error.localizedDescription)")
                settings.phoneModeEnabled = false
            }
        } else {
            phone?.stop()
            phoneURL = nil
        }
    }

    func phoneSnapshot() -> [String: Any] {
        var d: [String: Any] = ["status": isRunning ? "Listening · \(transcriber.engineName)" : "Not listening"]
        if let a = copilot.current {
            d["question"] = a.question
            d["mode"] = a.mode.label
            d["instant"] = a.instant
            d["full"] = a.full
            if a.isActive { d["status"] = "Writing…" }
        }
        return d
    }

    func phoneAction(_ action: String) {
        switch action {
        case "answer": copilot.answerNow()
        case "prev": copilot.navigate(-1)
        case "next": copilot.navigate(1)
        case "recap": copilot.recap()
        case "screen": analyzeScreen(.analyze)
        case "flag": flag(source: .phone)
        default: break
        }
    }

    // MARK: Screen analysis


    func captureScreen() async throws -> LLMImage {
        try await ScreenCapture.capture(preferred: settings.captureDisplayID, overlayFrame: windows?.overlay?.frame)
    }

    func queueScreenshot() async {
        guard queuedShots.count < Self.maxScreenshots else {
            show(.warning, "Up to \(Self.maxScreenshots) screenshots per analysis. Analyze or clear the queue.")
            return
        }
        do {
            queuedShots.append(try await captureScreen())
            show(.info, "Screenshot \(queuedShots.count) added. Press \(settings.hotkeys[.analyzeScreen]?.display ?? "Analyze") when ready.")
        } catch { show(.error, error.localizedDescription) }
    }

    /// Captures the screen now, adds any queued shots, and asks the vision model.
    func analyzeScreen(_ task: ScreenTask) {
        guard !capturing else { return }
        capturing = true
        Task {
            defer { capturing = false }
            do {
                // At most `maxScreenshots` per analysis: a full queue is sent as is, without a new capture.
                let images = queuedShots.count >= Self.maxScreenshots ? queuedShots : queuedShots + [try await captureScreen()]
                queuedShots = []
                copilot.startAnswer(question: "Screen · \(task.label)\(images.count > 1 ? " (\(images.count) screenshots)" : "")",
                                    mode: copilot.modeLock ?? .coding, isFollowUp: false, kind: .screen,
                                    images: images, extra: task.instruction, trigger: "screen")
            } catch { show(.error, error.localizedDescription) }
        }
    }
}
