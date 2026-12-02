import Foundation

/// `iView --extract <file>…`: what importing each file gives (the text, the basics read from it
/// and the time zone they resolve to), for checking resumes the app struggles with. Nothing is saved.
enum Diagnostics {
    static func extract(_ paths: [String], full: Bool) -> Int32 {
        guard !paths.isEmpty else {
            print("usage: iView --extract [--full] <file>…")
            return 2
        }
        var failed = false
        for path in paths {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            print("== \(url.lastPathComponent)")
            do {
                let text = try DocumentImporter.text(from: url)
                let facts = ResumeFacts.parse(text)
                var p = Profile()
                facts.apply(to: &p)
                let local = LocalFacts(profile: p)
                print("name: \(facts.name)\nheadline: \(facts.headline)\nplace: \(facts.place)")
                print("time zone: \(local.timeZone.isEmpty ? "(unknown)" : local.timeZone)\(local.timeZoneIsGuess ? " (main zone, a guess: the weather lookup refines it from the city)" : "")")
                print("characters: \(text.count)")
                print(full ? text : String(text.prefix(600)))
            } catch {
                failed = true
                print("error: \(error.localizedDescription)")
            }
            print("")
        }
        return failed ? 1 : 0
    }
}

/// `iView --audio-check [--play] [seconds]`: `AudioCheck` from the terminal. Asks for no permission,
/// and macOS judges permission by the app the terminal runs in, not iView.
extension Diagnostics {
    static func audioCheck(seconds: Double, play: Bool) -> Int32 {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: AudioCheck.Result?
        Task.detached {
            result = await AudioCheck.run(seconds: seconds, play: play, askPermission: false)
            done.signal()
        }
        done.wait()
        guard let r = result else { return 1 }
        print("system audio permission: \(r.systemPermission.rawValue)")
        for (name, c) in [("microphone", r.mic), ("system audio", r.system)] {
            if let c { print("\(name): \(c.buffers) buffers, \(c.sounding) with sound, peak level \(String(format: "%.4f", c.peak))") }
        }
        print("another app playing audio during the check: \(r.otherAppPlaying ? "yes" : "no")")
        r.lines.forEach { print($0) }
        return r.interviewerOK ? 0 : 1
    }
}
