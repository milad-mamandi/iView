import AVFoundation
import CoreAudio
import AudioToolbox

/// Who is speaking. The mic is always "me"; the system audio tap is always "interviewer".
enum Speaker: String, Codable, Hashable {
    case me, interviewer
    var label: String { self == .me ? "You" : "Interviewer" }
}

/// A live audio stream delivering buffers on a background thread.
protocol AudioSource: AnyObject {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)? { get set }
    func start() throws
    func stop()
}

enum AudioError: LocalizedError {
    case micInputUnavailable
    case micDenied
    case coreAudio(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .micInputUnavailable:
            "The selected microphone has no active input format. Check the input device in System Settings → Sound."
        case .micDenied:
            "Microphone access is off. Turn on iView in System Settings → Privacy & Security → Microphone."
        case .coreAudio(let what, let status):
            "Couldn't \(what) (\(status)). Allow iView under System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only."
        }
    }
}

// MARK: Microphone

final class MicCapture: AudioSource {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// Posts `.AVAudioEngineConfigurationChange` when the input device changes (it then stops).
    let engine = AVAudioEngine()
    private let wantsEchoCancellation: Bool
    private(set) var echoCancellation = false
    private var started = false

    init(echoCancellation: Bool) { self.wantsEchoCancellation = echoCancellation }

    /// Transport of the current system input, for diagnosing route changes from a trace.
    /// The device name and Bluetooth identifiers stay private.
    static var defaultInputTransport: String? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        var transport: UInt32 = 0
        property.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &transport) == noErr else { return nil }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeBuiltIn: return "built-in"
        case kAudioDeviceTransportTypeUSB: return "USB"
        default: return "other"
        }
    }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() throws {
        stop()
        let input = engine.inputNode
        var vpEnabled = false
        if wantsEchoCancellation {
            do {
                try input.setVoiceProcessingEnabled(true)
                // Don't turn down the call's audio while voice processing is active.
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                vpEnabled = true
            } catch {
                Log.warning(.audio, "Voice processing unavailable: \(error.localizedDescription)")
            }
        }
        echoCancellation = vpEnabled
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            stop()
            throw AudioError.micInputUnavailable
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            self?.onBuffer?(buffer)
        }
        started = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        let wasStarted = started
        let hadVP = echoCancellation
        started = false
        echoCancellation = false
        if wasStarted {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        if hadVP { try? engine.inputNode.setVoiceProcessingEnabled(false) }
    }

    deinit { stop() }
}

// MARK: System audio (Core Audio process tap)

/// Captures everything the Mac plays (Zoom, Meet in a browser, Teams…) without a virtual
/// audio driver, using a private process tap wrapped in a private aggregate device.
/// Requires the "System Audio Recording" permission (macOS 14.2+).
final class SystemAudioTap: AudioSource {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onFormatChange: (() -> Void)?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var format: AVAudioFormat?
    private var tapFormatListener: (AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)?
    private let queue = DispatchQueue(label: "iView.systemAudio", qos: .userInteractive)
    private let dispatchQueue = DispatchQueue(label: "iView.systemAudio.process", qos: .userInteractive)
    private let stateLock = NSLock()
    private var stopped = true
    private var formatDirty = false
    private static let queueKey = DispatchSpecificKey<Bool>()
    private static let dispatchQueueKey = DispatchSpecificKey<Bool>()

    init() {
        queue.setSpecific(key: Self.queueKey, value: true)
        dispatchQueue.setSpecific(key: Self.dispatchQueueKey, value: true)
    }

    func start() throws {
        stop()
        // Exclude our own process so mock-interview speech isn't transcribed twice.
        var excluded: [AudioObjectID] = []
        if let own = Self.processObject(pid: getpid()) { excluded.append(own) }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        desc.name = "iView system audio"

        var status = AudioHardwareCreateProcessTap(desc, &tapID)
        guard status == noErr else { throw AudioError.coreAudio("create the system audio tap", status) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd)
        guard status == noErr, let fmt = AVAudioFormat(streamDescription: &asbd) else {
            stop()
            throw AudioError.coreAudio("read the tap format", status)
        }
        format = fmt

        let tapBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.stateLock.withLock { self?.formatDirty = true }
            self?.onFormatChange?()
        }
        var listenerAddr = addr
        if AudioObjectAddPropertyListenerBlock(tapID, &listenerAddr, .main, tapBlock) == noErr {
            tapFormatListener = (tapID, listenerAddr, tapBlock)
        }

        // A tap-only aggregate exposes just the interviewer stream, even when the
        // output device also has microphone inputs or changes profile during a call.
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "iView Tap",
            kAudioAggregateDeviceUIDKey: "com.local.iview.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggregateID)
        guard status == noErr else { stop(); throw AudioError.coreAudio("create the capture device", status) }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self else { return }
            let active = self.stateLock.withLock { !self.stopped && !self.formatDirty }
            guard active, let format = self.format else { return }
            let expectedBuffers: UInt32 = format.isInterleaved ? 1 : format.channelCount
            guard input.pointee.mNumberBuffers == expectedBuffers,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
                  let copy = buffer.deepCopy() else { return }
            self.dispatchQueue.async { [weak self] in
                guard let self, self.stateLock.withLock({ !self.stopped }) else { return }
                self.onBuffer?(copy)
            }
        }
        guard status == noErr else { stop(); throw AudioError.coreAudio("attach to the capture device", status) }

        stateLock.withLock {
            stopped = false
            formatDirty = false
        }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { stop(); throw AudioError.coreAudio("start system audio capture", status) }
    }

    func stop() {
        stateLock.withLock {
            stopped = true
            formatDirty = false
        }
        if let (id, addr, block) = tapFormatListener {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(id, &a, .main, block)
            tapFormatListener = nil
        }
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
                if DispatchQueue.getSpecific(key: Self.queueKey) == nil { queue.sync {} }
            }
            if DispatchQueue.getSpecific(key: Self.dispatchQueueKey) == nil { dispatchQueue.sync {} }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        } else if DispatchQueue.getSpecific(key: Self.dispatchQueueKey) == nil {
            dispatchQueue.sync {}
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
    }

    deinit { stop() }

    private static func processObject(pid: pid_t) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}

extension SystemAudioTap {
    /// Whether any other process is sending audio to an output right now (a call, a video…).
    /// A tap that delivers only digital silence while this is true lacks the recording permission.
    static func otherProcessIsPlaying() -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &objects) == noErr else { return false }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        let own = getpid()
        for object in objects.prefix(count) {
            var pid: pid_t = 0
            var running: UInt32 = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size), runSize = UInt32(MemoryLayout<UInt32>.size)
            var pidAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var runAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(object, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid != own,
                  AudioObjectGetPropertyData(object, &runAddr, 0, nil, &runSize, &running) == noErr else { continue }
            if running != 0 { return true }
        }
        return false
    }
}

/// Calls back (on the main queue) when the default output or input device changes, e.g. AirPods
/// connecting as a call starts. Capture built on the old device would go quiet.
final class DefaultDeviceListener {
    private var registered: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init(output: @escaping () -> Void, input: @escaping () -> Void) {
        for (selector, handler) in [(kAudioHardwarePropertyDefaultOutputDevice, output), (kAudioHardwarePropertyDefaultInputDevice, input)] {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block) == noErr {
                registered.append((addr, block))
            }
        }
    }

    func cancel() {
        for (addr, block) in registered {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        }
        registered = []
    }

    deinit { cancel() }
}

/// The "System Audio Recording" permission. There's no public API for it: without it a tap is
/// created fine and records silence. This asks TCC directly (as Apple's own tools do), and
/// reports `.unknown` if that isn't possible on this macOS.
enum SystemAudioPermission {
    enum Status: String { case authorized, denied, unknown }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var status: Status {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Shows the system prompt if the user hasn't answered yet. Returns whether access is granted.
    static func request() async -> Bool {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { return false }
        let request = unsafeBitCast(sym, to: Request.self)
        return await withCheckedContinuation { c in request(service, nil) { c.resume(returning: $0) } }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
    static let howToAllow = "Allow iView in System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only, then start the session again."
}

// MARK: Conversion

extension AVAudioPCMBuffer {
    func deepCopy() -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else { return nil }
        copy.frameLength = frameLength
        let src = UnsafeMutableAudioBufferListPointer(mutableAudioBufferList)
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (s, d) in zip(src, dst) {
            guard let sp = s.mData, let dp = d.mData else { continue }
            memcpy(dp, sp, Int(min(s.mDataByteSize, d.mDataByteSize)))
        }
        return copy
    }
}

/// Resamples arbitrary input buffers to a fixed target format (e.g. 16 kHz mono Int16).
final class AudioResampler: @unchecked Sendable {
    let target: AVAudioFormat
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private var loggedError = false

    init(target: AVAudioFormat) { self.target = target }

    static let speech16k = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        lock.withLock {
            guard buffer.format.sampleRate > 0, buffer.frameLength > 0 else { return nil }
            let inputBuffer: AVAudioPCMBuffer
            if buffer.format.channelCount > 2,
               AVAudioConverter(from: buffer.format, to: target) == nil,
               let mono = Self.downmixToMonoFloat(buffer) {
                inputBuffer = mono
            } else {
                inputBuffer = buffer
            }
            if sourceFormat != inputBuffer.format {
                sourceFormat = inputBuffer.format
                converter = AVAudioConverter(from: inputBuffer.format, to: target)
                converter?.downmix = true
                if converter == nil, !loggedError {
                    loggedError = true
                    Log.error(.audio, "Audio converter unavailable for \(inputBuffer.format.channelCount)ch @ \(Int(inputBuffer.format.sampleRate)) Hz")
                }
            }
            guard let converter else { return nil }
            let ratio = target.sampleRate / inputBuffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio + 64)
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
            var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return inputBuffer
            }
            if let error {
                if !loggedError {
                    loggedError = true
                    Log.error(.audio, "Audio conversion failed: \(error.localizedDescription)")
                }
                converter.reset()
                return nil
            }
            return out.frameLength > 0 ? out : nil
        }
    }

    private static func downmixToMonoFloat(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channels > 0, frames > 0, buffer.format.commonFormat == .pcmFormatFloat32,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = mono.floatChannelData?[0] else { return nil }
        mono.frameLength = buffer.frameLength
        let scale = 1.0 / Float(channels)
        if let src = buffer.floatChannelData {
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += src[c][f] }
                dst[f] = sum * scale
            }
            return mono
        }
        if buffer.format.isInterleaved,
           let raw = buffer.audioBufferList.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) {
            for f in 0..<frames {
                var sum: Float = 0
                let base = f * channels
                for c in 0..<channels { sum += raw[base + c] }
                dst[f] = sum * scale
            }
            return mono
        }
        return nil
    }

    /// Little-endian Int16 bytes, as Deepgram's `linear16` encoding expects.
    static func int16Data(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.format.channelCount == 1, let ch = buffer.int16ChannelData else { return nil }
        return Data(bytes: ch[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
    }
}
