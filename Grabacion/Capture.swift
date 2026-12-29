import AVFoundation
import GrabacionCore
import OSLog

let log = Logger(subsystem: "dev.hilary.grabacion", category: "audio")

struct AudioInput: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let isUsb: Bool

    init(_ port: AVAudioSessionPortDescription) {
        id = port.uid
        isUsb = port.portType == .usbAudio
        name = port.portType == .builtInMic ? "Micrófono del iPhone" : port.portName
    }
}

enum CaptureError: LocalizedError {
    case missing(String), wrongRoute(String), noFormat(String)

    var errorDescription: String? {
        switch self {
        case .missing(let name): "\(name) ya no está conectada."
        case .wrongRoute(let name): "iOS no abrió \(name). No se usa otra entrada en su lugar."
        case .noFormat(let name): "iOS abrió \(name), pero sin un formato de audio válido."
        }
    }
}

enum CaptureEvent: Sendable {
    case started
    case measured(Double)
    /// The take was closed by the capture itself: WAV full or write error.
    case takeEnded(Take?, full: Bool)
    /// iOS moved to another input. No audio from it was used.
    case wrongInput
}

/// Where the processed audio goes besides the take. Called from the audio thread: never wait here.
protocol AudioSink: Sendable {
    /// `hostTime` is that of the first sample.
    func appendAudio(_ block: Block, hostTime: UInt64?)
}

/// The shared audio session, kept in a category that lists inputs.
enum Session {
    static var shared: AVAudioSession { .sharedInstance() }

    /// `.measurement` turns off as much of the system processing as iOS allows.
    static func prepareToRecord() throws {
        // Setting it again could post another route change, which asks for the inputs again.
        guard shared.category != .playAndRecord || shared.mode != .measurement else { return }
        // Mixable: another app playing sound must not pause a take.
        try shared.setCategory(.playAndRecord, mode: .measurement, options: .mixWithOthers)
    }

    static func inputs() -> [AudioInput] {
        (shared.availableInputs ?? []).map(AudioInput.init).sorted { $0.isUsb && !$1.isUsb }
    }

    static func usbOutputs() -> [String] {
        shared.currentRoute.outputs.filter { $0.portType == .usbAudio }.map(\.portName)
    }

    static func isRouted(to input: AudioInput) -> Bool {
        shared.currentRoute.inputs.contains { $0.uid == input.id }
    }

    static func activate(_ input: AudioInput) throws {
        try prepareToRecord()
        guard let port = shared.availableInputs?.first(where: { $0.uid == input.id }) else {
            throw CaptureError.missing(input.name)
        }
        try shared.setPreferredInput(port)
        try shared.setPreferredSampleRate(48000)
        try? shared.setPrefersNoInterruptionsFromSystemAlerts(true)
        try shared.setActive(true)
        // The route can lag, and reading the format before it settles gives the phone mic's.
        for _ in 0..<30 where !isRouted(to: input) { Thread.sleep(forTimeInterval: 0.03) }
        guard isRouted(to: input) else { throw CaptureError.wrongRoute(input.name) }
        // Only valid on an active session, and a mono input rejects it.
        guard shared.maximumInputNumberOfChannels >= 2 else { return }
        try? shared.setPreferredInputNumberOfChannels(2)
        // The change can take a moment, and the capture keeps the format it reads next.
        for _ in 0..<10 where shared.inputNumberOfChannels < 2 { Thread.sleep(forTimeInterval: 0.03) }
    }

    static func deactivate() {
        do {
            try shared.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            log.error("deactivate: \(error)")
        }
    }
}

/// One open input. The tap runs on an audio thread; everything it shares is behind `lock`.
final class Capture: @unchecked Sendable {
    let input: AudioInput
    let sampleRate: Double
    let channels: Int

    /// Main actor only. New on every start: a reused one can keep the format of the old hardware.
    private var engine = AVAudioEngine()
    private let onEvent: @MainActor (CaptureEvent) -> Void

    private let lock = NSLock()
    private var chain: SignalChain
    private var writer: WavWriter?
    private var sink: (any AudioSink)?
    private var finished: Take?
    private var started = false
    private var closed = false

    /// `onEvent` runs on the main actor, never after `close()`.
    @MainActor
    init(
        input: AudioInput, gainDb: Double, limiterEnabled: Bool,
        onEvent: @escaping @MainActor (CaptureEvent) -> Void
    ) throws {
        try Session.activate(input)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noFormat(input.name) }
        self.input = input
        self.onEvent = onEvent
        sampleRate = format.sampleRate
        // A multichannel console gives its channels 1 and 2.
        channels = min(2, Int(format.channelCount))
        chain = SignalChain(sampleRate: format.sampleRate, gainDb: gainDb, limiterEnabled: limiterEnabled)
        try start(format)
        log.info("opened \(input.name): \(format)")
    }

    private func start(_ format: AVAudioFormat) throws {
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            self?.receive(buffer, at: time)
        }
        engine.prepare()
        try engine.start()
    }

    /// Continues after a call, or after iOS reconfigured the hardware, in the same take.
    @MainActor
    func resume() throws {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        try Session.activate(input)
        engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate == sampleRate, Int(format.channelCount) >= channels else {
            throw CaptureError.noFormat(input.name)
        }
        try start(format)
    }

    var isRunning: Bool { engine.isRunning }

    func withChain<T>(_ action: (inout SignalChain) -> T) -> T { lock.withLock { action(&chain) } }

    var framesRecorded: Int { lock.withLock { writer?.framesWritten ?? 0 } }

    var bytesRecorded: Int { lock.withLock { writer?.bytesWritten ?? 0 } }

    /// The processed audio also goes there until it is set to nil.
    func feed(_ next: (any AudioSink)?) { lock.withLock { sink = next } }

    func startTake(_ url: URL, bitDepth: Int) throws {
        let format = WavFormat(sampleRate: Int(sampleRate), channels: channels, bitDepth: bitDepth)
        let next = try WavWriter(url: url, format: format)
        lock.withLock {
            finished = nil
            writer = next
            // From here on the waveform is the take.
            chain.history.reset()
        }
    }

    /// Closes the current take, or returns the one the audio thread closed first.
    /// Nil when it could not be saved.
    func stopTake() -> Take? {
        lock.withLock {
            if writer != nil { closeWriter() }
            return finished
        }
    }

    /// Stops the input. Stop the take first if it has to be kept.
    func close() {
        lock.withLock { closed = true }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        Session.deactivate()
    }

    /// Call with `lock` held.
    private func closeWriter() {
        do {
            finished = try writer?.close()
        } catch {
            log.error("close take: \(error)")
            finished = nil
        }
        writer = nil
    }

    private func send(_ event: CaptureEvent) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard !self.lock.withLock({ self.closed }) else { return }
                self.onEvent(event)
            }
        }
    }

    private func receive(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        // iOS falls back to the phone mic when the console goes away. That must never reach the take.
        guard Session.isRouted(to: input) else { return send(.wrongInput) }
        guard let samples = buffer.floatChannelData, Int(buffer.format.channelCount) >= channels else { return }
        let stride = buffer.stride
        let frames = Int(buffer.frameLength)
        var block: Block = (0..<channels).map { c in (0..<frames).map { samples[c][$0 * stride] } }

        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        if !started {
            started = true
            send(.started)
        }
        if let peak = chain.process(&block) { send(.measured(peak)) }
        sink?.appendAudio(block, hostTime: time.isHostTimeValid ? time.hostTime : nil)
        guard let writer else { return }
        do {
            try writer.write(block)
            if writer.isFull {
                closeWriter()
                send(.takeEnded(finished, full: true))
            }
        } catch {
            log.error("write take: \(error)")
            closeWriter()
            send(.takeEnded(finished, full: false))
        }
    }
}
