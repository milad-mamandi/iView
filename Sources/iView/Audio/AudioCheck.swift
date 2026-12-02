import AVFoundation
import Foundation

/// Opens the microphone and the system audio tap for a few seconds (optionally playing a sound)
/// and reports what each actually delivers. Settings → Speech → "Check audio" runs it before an
/// interview; `iView --audio-check` runs it from the terminal (as the terminal, permission-wise).
enum AudioCheck {
    struct Channel: Equatable {
        var buffers = 0
        var sounding = 0
        var peak: Float = 0
        var heard: Bool { sounding > 0 }
    }

    struct Result {
        var micAllowed: Bool
        var systemPermission: SystemAudioPermission.Status
        var mic: Channel?
        var system: Channel?
        var micError: String?
        var systemError: String?
        var otherAppPlaying: Bool

        /// The system audio channel works: the interviewer will be heard.
        var interviewerOK: Bool { system?.heard == true }
        var needsSystemPermission: Bool {
            systemPermission == .denied || (system.map { $0.buffers > 0 && !$0.heard } == true && otherAppPlaying)
        }

        var lines: [String] {
            var out: [String] = []
            if !micAllowed { out.append("Microphone: not allowed. Turn on iView in System Settings → Privacy & Security → Microphone.") }
            else if let e = micError { out.append("Microphone: couldn't start (\(e)).") }
            else if let m = mic { out.append(m.heard ? "Microphone: OK." : "Microphone: silent. Check the input device in System Settings → Sound, and that it isn't muted.") }
            if let e = systemError { out.append("Interviewer (system audio): couldn't start (\(e)).") }
            else if let s = system {
                if s.buffers == 0 { out.append("Interviewer (system audio): no audio delivered at all. Restart the Mac's audio (or the Mac) and try again.") }
                else if s.heard { out.append("Interviewer (system audio): OK.") }
                else if otherAppPlaying || systemPermission == .denied {
                    out.append("Interviewer (system audio): only silence while sound was playing, so iView lacks permission. \(SystemAudioPermission.howToAllow)")
                } else { out.append("Interviewer (system audio): nothing was playing to hear. Play something and check again.") }
            }
            return out
        }
    }

    private final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var channel = Channel()
        func add(_ b: AVAudioPCMBuffer) {
            let rms = LiveTranscriber.rms(b)
            lock.withLock {
                channel.buffers += 1
                if rms > 0 { channel.sounding += 1 }
                channel.peak = max(channel.peak, rms)
            }
        }
        var value: Channel { lock.withLock { channel } }
    }

    /// `askPermission` shows the system prompts if they haven't been answered (only when the user
    /// asked for the check). `play` plays a short system sound for the tap to hear.
    static func run(seconds: Double = 3, play: Bool, askPermission: Bool, echoCancellation: Bool = false) async -> Result {
        let micAllowed = askPermission ? await MicCapture.requestPermission()
            : AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if askPermission, SystemAudioPermission.status == .unknown { _ = await SystemAudioPermission.request() }
        var result = Result(micAllowed: micAllowed, systemPermission: SystemAudioPermission.status, otherAppPlaying: false)

        let micMeter = Meter(), tapMeter = Meter()
        var mic: MicCapture?
        if micAllowed {
            let m = MicCapture(echoCancellation: echoCancellation)
            m.onBuffer = { micMeter.add($0) }
            do { try m.start(); mic = m } catch { result.micError = error.localizedDescription }
        }
        let tap = SystemAudioTap()
        tap.onBuffer = { tapMeter.add($0) }
        var tapStarted = false
        do { try tap.start(); tapStarted = true } catch { result.systemError = error.localizedDescription }
        var player: Process?
        if play {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            p.arguments = ["/System/Library/Sounds/Submarine.aiff"]
            try? p.run()
            player = p
        }
        try? await Task.sleep(for: .seconds(min(seconds, 1)))
        result.otherAppPlaying = SystemAudioTap.otherProcessIsPlaying()
        try? await Task.sleep(for: .seconds(max(0, seconds - 1)))
        player?.terminate()
        mic?.stop()
        tap.stop()
        if mic != nil { result.mic = micMeter.value }
        if tapStarted { result.system = tapMeter.value }
        return result
    }
}
