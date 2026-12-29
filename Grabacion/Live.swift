import AVFoundation
import GrabacionCore
import HaishinKit
import Logboard
import OSLog
import RTMPHaishinKit

private let liveLog = Logger(subsystem: "dev.hilary.grabacion", category: "live")

private let outputRate = 48_000.0
/// HaishinKit presents every frame 66 ms late, and the AAC encoder already delays the audio by
/// its priming: the audio is placed this much later so both arrive together.
private let audioShift = 0.066 - 2112.0 / outputRate
/// HaishinKit keeps 16384 frames: longer blocks would overwrite themselves.
private let chunkFrames = 4096
/// A publication that dies sooner than this never really worked.
private let stableSeconds = 5.0
private let connectSeconds = 15.0

/// HaishinKit prints what the server answers, which can repeat the stream secret.
private let silenceLibraryLogs: Void = {
    for identifier in [kHaishinKitIdentifier, kRTMPHaishinKitIdentifier] {
        LBLogger.with(identifier).level = .error
    }
}()

enum LiveState: Equatable, Sendable {
    case connecting, live, reconnecting
    case ended(String)
    case failed(String)
}

struct LiveStatus: Equatable, Sendable {
    var state = LiveState.connecting
    var weak = false
    /// No camera frames are arriving: viewers see a still picture.
    var videoStalled = false
    /// As the library measured it in the last second; nil until it reports.
    var sentBytesPerSecond: Int?
}

struct LiveSettings: Sendable {
    let server: String
    let secret: String
    let width: Int
    let height: Int
    let videoBitRate: Int
}

/// One live broadcast. Everything mutable belongs to the actor; audio and camera only enqueue.
actor LiveStreamer {
    private enum Input: Sendable {
        case audio(Block, rate: Double, seconds: Double?)
        case video(CMSampleBuffer)
        case tick
    }

    /// Why a publication has to be closed.
    private enum Break { case lost, restart }

    private let settings: LiveSettings
    private let onStatus: @Sendable (LiveStatus) -> Void
    private let inputs: AsyncStream<Input>.Continuation
    private let queue: AsyncStream<Input>

    private var status = LiveStatus()
    private var rate: BitRateController
    private var connection: RTMPConnection?
    private var stream: RTMPStream?
    private var breaker: AsyncStream<Break>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var stopped = false

    private var everStable = false
    private var downSince: Double?
    private var attempt = 0

    // The current publication. Both tracks of RTMP start at zero, so they share `start`.
    private var publishing = false
    private var publishedAt = 0.0
    private var start: Double?
    private var startedWithVideo = false
    private var aligner = AudioAligner(sampleRate: outputRate)
    private var waiting: [(Block, Double)] = []
    private var lastReport = 0.0
    private var ticks = 0

    private var lastFrame: CMSampleBuffer?
    private var lastFrameAt = 0.0
    private var resampler: AVAudioConverter?

    init(settings: LiveSettings, onStatus: @escaping @Sendable (LiveStatus) -> Void) {
        _ = silenceLibraryLogs
        self.settings = settings
        self.onStatus = onStatus
        rate = BitRateController(maximum: settings.videoBitRate)
        // Bounded: if the actor ever fell behind, the aligner fills what was lost.
        (queue, inputs) = AsyncStream<Input>.makeStream(bufferingPolicy: .bufferingNewest(90))
    }

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    /// From the audio thread: never waits. `hostTime` is that of the first sample.
    nonisolated func appendAudio(_ block: Block, sampleRate: Double, hostTime: UInt64?) {
        inputs.yield(.audio(block, rate: sampleRate, seconds: hostTime.map { AVAudioTime.seconds(forHostTime: $0) }))
    }

    /// An upright frame timed on the host clock.
    nonisolated func appendVideo(_ sample: CMSampleBuffer) { inputs.yield(.video(sample)) }

    func begin() {
        guard tasks.isEmpty, !stopped else { return }
        let queue = queue
        let inputs = inputs
        tasks = [
            Task { for await input in queue { await self.receive(input) } },
            Task {
                while !Task.isCancelled {
                    inputs.yield(.tick)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            },
            Task { await self.run() },
        ]
    }

    /// The app is on screen again: whatever was lost meanwhile gets the whole retry window.
    func foreground() {
        downSince = nil
        attempt = 0
    }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        publishing = false
        tasks.forEach { $0.cancel() }
        inputs.finish()
        breaker?.finish()
        lastFrame = nil
        await close(connection, stream)
    }

    // MARK: - Connection

    private func run() async {
        while !Task.isCancelled {
            emit(everStable ? .reconnecting : .connecting)
            let (breaks, breaker) = AsyncStream<Break>.makeStream()
            self.breaker = breaker
            var published: Double?
            var failure = ""
            do {
                try await open()
                published = Self.now()
                emit(.live)
                var reason = Break.lost
                for await next in breaks {
                    reason = next
                    break
                }
                await discard()
                if Task.isCancelled { return }
                if reason == .restart {
                    // Counts before reopening: if that fails, it retries like any other cut.
                    if let published, Self.now() - published > stableSeconds { becameStable() }
                    continue
                }
            } catch {
                failure = (error as? Failure)?.message ?? "No se pudo conectar."
                await discard()
                if Task.isCancelled { return }
            }
            if let published, Self.now() - published > stableSeconds {
                becameStable()
            } else if !everStable {
                return emit(.failed(published == nil ? failure : Failure.refused.message))
            }
            let since = downSince ?? Self.now()
            downSince = since
            guard let delay = retryDelay(attempt: attempt, elapsed: Self.now() - since) else {
                return emit(.ended("Se cortó la conexión y no volvió en 2 minutos. La transmisión terminó."))
            }
            attempt += 1
            emit(.reconnecting)
            try? await Task.sleep(for: .seconds(delay))
        }
    }

    private func becameStable() {
        everStable = true
        downSince = nil
        attempt = 0
    }

    private enum Failure: Error {
        case unreachable, rejected, refused

        var message: String {
            switch self {
            case .unreachable: "Sin internet o no se llega al servidor. Revisá la red y la dirección."
            case .rejected: "El servidor rechazó la conexión. Revisá la dirección."
            case .refused: "No se aceptó la clave: está mal copiada, vencida o ya en uso."
            }
        }
    }

    /// Errors from the library are never logged or shown: they can carry the secret.
    private func open() async throws {
        let connection = RTMPConnection(requestTimeout: 8000)
        let stream = RTMPStream(connection: connection)
        self.connection = connection
        self.stream = stream
        rate.restart()
        do {
            try await stream.setVideoSettings(videoSettings())
            try await stream.setAudioSettings(AudioCodecSettings(bitRate: streamAudioBitRate, sampleRate: outputRate))
        } catch {
            liveLog.error("encoder settings rejected")
            throw Failure.rejected
        }
        await stream.setVideoInputBufferCounts(5)
        await stream.setBitRateStrategy(NetworkWatch(maximum: settings.videoBitRate) { [weak self] queued, sent in
            await self?.network(queued: queued, sent: sent)
        })
        // Appended before publishing only so the stream metadata describes both tracks.
        if let lastFrame { await stream.append(lastFrame) }
        if let silence = Self.buffer([[0], [0]]) { await stream.append(silence, when: AVAudioTime(hostTime: mach_absolute_time())) }

        // The library waits for the server's handshake without a limit of its own.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(connectSeconds))
            try? await connection.close()
        }
        defer { watchdog.cancel() }
        do {
            _ = try await connection.connect(settings.server.trimmingSuffix("/"))
        } catch RTMPConnection.Error.requestFailed {
            liveLog.error("connect rejected")
            throw Failure.rejected
        } catch {
            liveLog.error("connect failed")
            throw Failure.unreachable
        }
        try Task.checkCancellation()
        do {
            _ = try await stream.publish(settings.secret)
        } catch {
            liveLog.error("publish refused")
            throw Failure.refused
        }
        // The library subscribes to its encoders just after publish returns: what came before is lost.
        try await Task.sleep(for: .milliseconds(200))
        start = nil
        startedWithVideo = false
        waiting = []
        publishedAt = Self.now()
        lastReport = publishedAt
        publishing = true
    }

    private func videoSettings() -> VideoCodecSettings {
        VideoCodecSettings(
            videoSize: CGSize(width: settings.width, height: settings.height),
            bitRate: rate.bitRate,
            profileLevel: kVTProfileLevel_H264_High_AutoLevel as String,
            maxKeyFrameIntervalDuration: 2,
            allowFrameReordering: false,
            // The library sets its own from the first bit rate and never raises them again.
            dataRateLimits: [Double(settings.videoBitRate) / 8 * 1.5, 1],
            // Without it an iPhone does not keep the keyframe interval.
            isLowLatencyRateControlEnabled: true,
            expectedFrameRate: 30
        )
    }

    private func discard() async {
        publishing = false
        let old = (connection, stream)
        connection = nil
        stream = nil
        // Not awaited: on a dead network closing takes as long as the request timeout.
        Task { await self.close(old.0, old.1) }
    }

    private func close(_ connection: RTMPConnection?, _ stream: RTMPStream?) async {
        // The library waits for an answer some servers never send, with the connection still open:
        // until it closes, the server holds the secret as in use.
        Task { _ = try? await stream?.close() }
        try? await Task.sleep(for: .seconds(1))
        try? await connection?.close()
    }

    private func drop(_ reason: Break) {
        guard publishing else { return }
        publishing = false
        breaker?.yield(reason)
    }

    // MARK: - Media

    private func receive(_ input: Input) async {
        guard !stopped else { return }
        switch input {
        case .audio(let block, let sampleRate, let seconds): await audio(block, sampleRate, seconds)
        case .video(let sample): await video(sample)
        case .tick: await tick()
        }
    }

    private func video(_ sample: CMSampleBuffer) async {
        lastFrame = sample
        lastFrameAt = Self.now()
        guard publishing, let stream else { return }
        let time = sample.presentationTimeStamp.seconds
        if let start {
            // The publication began without a picture: its video would start out of sync.
            if !startedWithVideo { return drop(.restart) }
            guard time > start, !rate.dropsVideo else { return }
            await stream.append(sample)
        } else {
            guard time >= publishedAt - 0.5 else { return }
            start = time
            startedWithVideo = true
            await stream.append(sample)
            await flushWaiting()
        }
    }

    private func audio(_ block: Block, _ sampleRate: Double, _ seconds: Double?) async {
        guard publishing, let samples = stereo48k(block, sampleRate) else { return }
        // Without a time it is placed right after what there is.
        let time = seconds ?? (start ?? publishedAt) + Double(aligner.frames) / outputRate
        if start == nil {
            waiting.append((samples, time))
            if waiting.count > 30 { waiting.removeFirst() }
        } else {
            await write(samples, at: time)
        }
    }

    private func flushWaiting() async {
        aligner = AudioAligner(sampleRate: outputRate)
        let held = waiting
        waiting = []
        for (block, time) in held { await write(block, at: time) }
    }

    private func write(_ block: Block, at time: Double) async {
        guard publishing, let stream, let start else { return }
        let position = aligner.frames
        if time - start - Double(position) / outputRate > 5 { return drop(.restart) }
        let samples = aligner.align(block, at: time - start + audioShift)
        let count = samples.first?.count ?? 0
        for offset in stride(from: 0, to: count, by: chunkFrames) {
            let range = offset..<min(count, offset + chunkFrames)
            guard let buffer = Self.buffer(samples.map { Array($0[range]) }) else { return }
            let frame = position + offset
            let when = AVAudioTime(
                hostTime: AVAudioTime.hostTime(forSeconds: start + Double(frame) / outputRate),
                sampleTime: AVAudioFramePosition(frame), atRate: outputRate
            )
            await stream.append(buffer, when: when)
        }
    }

    private func tick() async {
        let now = Self.now()
        var next = status
        next.videoStalled = now - lastFrameAt > 2
        next.weak = publishing && rate.isWeak
        if !publishing { next.sentBytesPerSecond = nil }
        update(next)
        guard publishing else { return }
        if start == nil, now - publishedAt > 1 {
            start = publishedAt
            await flushWaiting()
        }
        // The input is gone or paused: silence keeps the broadcast going.
        if let start {
            let written = start + Double(aligner.frames) / outputRate - audioShift
            // After a long suspension a new publication is cheaper than that much silence.
            if now - written > 5 { return drop(.restart) }
            if now - written > 0.5 {
                let frames = Int((now - written - 0.4) * outputRate)
                await write([[Float]](repeating: [Float](repeating: 0, count: frames), count: 2), at: written)
            }
        }
        ticks += 1
        guard ticks % 10 == 0, let stream else { return }
        // A lost socket idles the stream at once; the connection only says so after a timeout.
        // Network reports come once a second while the connection is alive.
        if await stream.readyState != .publishing || now - lastReport > 12 { drop(.lost) }
    }

    private func network(queued: Int, sent: Int) async {
        guard publishing, let stream else { return }
        lastReport = Self.now()
        var next = status
        next.sentBytesPerSecond = sent
        update(next)
        let before = rate.bitRate
        rate.update(queuedBytes: queued, sentBytesPerSecond: sent)
        if rate.stalled { return drop(.lost) }
        guard rate.bitRate != before else { return }
        var video = await stream.videoSettings
        video.bitRate = rate.bitRate
        do {
            try await stream.setVideoSettings(video)
        } catch {
            liveLog.error("bit rate not applied")
        }
    }

    /// What the stream gets: 48 kHz, two channels, whatever the input gives.
    private func stereo48k(_ block: Block, _ sampleRate: Double) -> Block? {
        guard let left = block.first, !left.isEmpty else { return nil }
        let both = block.count > 1 ? [left, block[1]] : [left, left]
        guard sampleRate != outputRate else { return both }
        if resampler?.inputFormat.sampleRate != sampleRate {
            resampler = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2).flatMap { from in
                AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 2).flatMap { AVAudioConverter(from: from, to: $0) }
            }
        }
        let capacity = AVAudioFrameCount(Double(left.count) * outputRate / sampleRate) + 64
        guard let resampler, let source = Self.buffer(both, rate: sampleRate),
              let target = AVAudioPCMBuffer(pcmFormat: resampler.outputFormat, frameCapacity: capacity)
        else { return nil }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = source
        var error: NSError?
        resampler.convert(to: target, error: &error) { _, state in
            defer { pending = nil }
            state.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
        guard error == nil, let data = target.floatChannelData else { return nil }
        return (0..<2).map { Array(UnsafeBufferPointer(start: data[$0], count: Int(target.frameLength))) }
    }

    private static func buffer(_ block: Block, rate: Double = outputRate) -> AVAudioPCMBuffer? {
        let frames = block[0].count
        guard frames > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(block.count)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let data = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for (c, channel) in block.enumerated() {
            channel.withUnsafeBufferPointer { data[c].update(from: $0.baseAddress!, count: frames) }
        }
        return buffer
    }

    // MARK: - Status

    private func emit(_ state: LiveState) {
        var next = status
        next.state = state
        if state != .live { next.sentBytesPerSecond = nil }
        update(next)
    }

    private func update(_ next: LiveStatus) {
        guard !stopped, next != status else { return }
        status = next
        onStatus(next)
    }
}

/// Reports what is waiting to be sent; the decisions are `BitRateController`'s.
private struct NetworkWatch: StreamBitRateStrategy {
    let mamimumVideoBitRate: Int
    let mamimumAudioBitRate = streamAudioBitRate
    let report: @Sendable (Int, Int) async -> Void

    init(maximum: Int, report: @escaping @Sendable (Int, Int) async -> Void) {
        mamimumVideoBitRate = maximum
        self.report = report
    }

    func adjustBitrate(_ event: NetworkMonitorEvent, stream: some StreamConvertible) async {
        switch event {
        case .status(let now), .publishInsufficientBWOccured(let now):
            await report(now.currentQueueBytesOut, now.currentBytesOutPerSecond)
        case .reset: break
        }
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
