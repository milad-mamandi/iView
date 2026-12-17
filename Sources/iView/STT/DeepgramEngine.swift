import AVFoundation
import Foundation

/// Deepgram live streaming over a WebSocket: ~300 ms interim results plus endpointing.
final class DeepgramEngine: NSObject, STTEngine, URLSessionWebSocketDelegate {
    let name = "Deepgram"
    var onEvent: ((TranscriptEvent) -> Void)?
    var onError: ((Error) -> Void)?

    private let apiKey: String
    private let language: String
    private let keyterms: [String]
    private let resampler = AudioResampler(target: AudioResampler.speech16k)
    private var session: URLSession?
    /// Read from the audio thread in `append`, so access goes through `lock`.
    private var _socket: URLSessionWebSocketTask?
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask? {
        get { lock.withLock { _socket } }
        set { lock.withLock { _socket = newValue } }
    }
    private var keepAlive: Timer?
    private var opened: CheckedContinuation<Void, Error>?
    private var closedByUs = false
    private var errorReported = false
    private var consecutiveSendErrors = 0

    init(apiKey: String, language: String, keyterms: [String] = []) {
        self.apiKey = apiKey
        self.language = language
        self.keyterms = keyterms
    }

    /// Nova-3 covers English and the major European languages; Nova-2 has the widest coverage.
    static func model(for language: String) -> String {
        let nova3 = ["en", "es", "fr", "de", "it", "pt", "nl", "ja", "ru", "hi"]
        return nova3.contains(String(language.prefix(2))) ? "nova-3" : "nova-2"
    }

    /// Silence that ends a turn (`utterance_end_ms`). Imported transcripts are split the same way (`TranscriptImport`).
    static let turnEndSeconds: TimeInterval = 1.2
    /// Pause after which words are made final (`endpointing`).
    static let endpointingSeconds: TimeInterval = 0.4

    static func testKey(_ apiKey: String) async throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "Deepgram", code: 400, userInfo: [NSLocalizedDescriptionKey: "Enter a Deepgram API key first."])
        }
        var request = URLRequest(url: URL(string: "https://api.deepgram.com/v1/projects")!, timeoutInterval: 10)
        request.setValue("Token \(trimmed)", forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "Deepgram", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unexpected response from Deepgram."])
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (http.statusCode == 401 || http.statusCode == 403)
                ? "Invalid Deepgram API key."
                : "Deepgram returned HTTP \(http.statusCode)."
            throw NSError(domain: "Deepgram", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    static func url(language: String, keyterms: [String] = []) -> URL {
        var c = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        let dgModel = model(for: language)
        var items: [URLQueryItem] = [
            .init(name: "model", value: dgModel),
            .init(name: "language", value: language),
            .init(name: "encoding", value: "linear16"),
            .init(name: "sample_rate", value: "16000"),
            .init(name: "channels", value: "1"),
            .init(name: "interim_results", value: "true"),
            .init(name: "smart_format", value: "true"),
            .init(name: "punctuate", value: "true"),
            .init(name: "endpointing", value: String(Int(endpointingSeconds * 1000))),
            .init(name: "utterance_end_ms", value: String(Int(turnEndSeconds * 1000))),
            .init(name: "vad_events", value: "true"),
        ]
        // Only Nova-3 accepts `keyterm` (Nova-2 rejects it).
        if dgModel == "nova-3" {
            for term in STTKeyterms.bounded(keyterms) {
                items.append(.init(name: "keyterm", value: term))
            }
        }
        c.queryItems = items
        return c.url!
    }

    func start() async throws {
        var request = URLRequest(url: Self.url(language: language, keyterms: keyterms))
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        self.session = session
        self.socket = socket
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self else { return }
            self.failOpen(LLMError.badResponse("Deepgram connection timed out"))
            session.invalidateAndCancel()
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    let startNow = lock.withLock { () -> Bool in
                        guard !closedByUs else { return false }
                        opened = c
                        return true
                    }
                    if startNow {
                        socket.resume()
                    } else {
                        c.resume(throwing: CancellationError())
                    }
                }
            } onCancel: {
                self.failOpen(CancellationError())
                session.invalidateAndCancel()
            }
            timeoutTask.cancel()
        } catch {
            timeoutTask.cancel()
            lock.withLock { closedByUs = true; _socket = nil }
            session.invalidateAndCancel()
            self.session = nil
            throw error
        }
        receive()
        await MainActor.run {
            keepAlive = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                self?.socket?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let socket, let out = resampler.convert(buffer), let data = AudioResampler.int16Data(out) else { return }
        socket.send(.data(data)) { [weak self] error in
            guard let self else { return }
            let fail: Error? = self.lock.withLock {
                if let error {
                    self.consecutiveSendErrors += 1
                    return self.consecutiveSendErrors >= 3 ? error : nil
                } else {
                    self.consecutiveSendErrors = 0
                    return nil
                }
            }
            if let fail { self.failOnce(fail) }
        }
    }

    func stop() async {
        let alreadyClosed = lock.withLock {
            let was = closedByUs || errorReported
            closedByUs = true
            return was
        }
        await MainActor.run { keepAlive?.invalidate(); keepAlive = nil }
        if !alreadyClosed {
            socket?.send(.string(#"{"type":"CloseStream"}"#)) { _ in }
            try? await Task.sleep(for: .milliseconds(300))
        }
        socket?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        socket = nil
        session = nil
    }

    private func receive() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message { self.handle(text) }
                self.receive()
            case .failure(let error):
                self.failOnce(error)
            }
        }
    }

    /// Parses one Deepgram message into transcript events. Exposed for tests.
    static func events(from text: String) -> [TranscriptEvent] {
        guard let obj = SSE.json(text), let type = obj["type"] as? String else { return [] }
        if type == "UtteranceEnd" { return [.utteranceEnd] }
        guard type == "Results",
              let channel = obj["channel"] as? [String: Any],
              let alt = (channel["alternatives"] as? [[String: Any]])?.first,
              let transcript = alt["transcript"] as? String else { return [] }
        let isFinal = obj["is_final"] as? Bool ?? false
        // A turn ends only on UtteranceEnd (1.2 s without words). `speech_final` fires after a 400 ms
        // pause, which splits questions mid-sentence and triggers answers to half a question.
        return transcript.isEmpty ? [] : [isFinal ? .final(transcript) : .interim(transcript)]
    }

    private func handle(_ text: String) {
        for e in Self.events(from: text) { onEvent?(e) }
    }

    private func failOpen(_ error: Error) {
        let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            let c = opened
            opened = nil
            return c
        }
        cont?.resume(throwing: error)
    }

    private func failOnce(_ error: Error) {
        let shouldReport = lock.withLock { () -> Bool in
            guard !closedByUs, !errorReported else { return false }
            errorReported = true
            return true
        }
        if shouldReport { onError?(error) }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            let c = opened
            opened = nil
            return c
        }
        cont?.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let err = error ?? (status.map { LLMError.http($0, "Deepgram connection closed") })
        let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            let c = opened
            opened = nil
            return c
        }
        if let cont {
            cont.resume(throwing: err ?? LLMError.badResponse("Deepgram connection failed"))
        } else if let err {
            failOnce(err)
        }
    }
}
