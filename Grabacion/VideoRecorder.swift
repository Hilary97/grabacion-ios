import AVFoundation
import GrabacionCore
import OSLog

private let videoLog = Logger(subsystem: "dev.hilary.grabacion", category: "video")

/// What the file keeps if the app dies while recording: everything but the last seconds.
private let fragmentSeconds = 2.0
/// The input delivers its audio late: this long is waited for the end of it.
private let audioTail = 0.3
private let maxPendingBlocks = 20
private let audioBitRate = 256_000

/// Writes one video: camera frames plus the audio already processed by the app.
/// Everything mutable is confined to `VideoRecorder.queue`.
final class VideoRecorder: AudioSink, @unchecked Sendable {
    /// Also the camera's delegate queue, so frames arrive where they are written.
    static let queue = DispatchQueue(label: "dev.hilary.grabacion.video")

    private enum State { case waiting, writing, ending, done }

    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput
    private let audioFormat: CMAudioFormatDescription
    private let sampleRate: Double
    private let channels: Int
    /// The camera's clock: audio times are converted to it.
    private let clock: CMClock
    /// Called once, on `queue`, when the file cannot be written any further.
    private let onFailure: @Sendable () -> Void

    private var state = State.waiting
    private var aligner: AudioAligner
    private var start = CMTime.zero
    private var end = CMTime.zero
    /// Audio that came before the first frame: part of it may belong after it.
    private var pending: [(Block, CMTime?)] = []

    init(
        url: URL, videoSettings: [String: Any], transform: CGAffineTransform,
        sampleRate: Double, channels: Int, clock: CMClock, onFailure: @escaping @Sendable () -> Void
    ) throws {
        self.url = url
        self.sampleRate = sampleRate
        self.channels = channels
        self.clock = clock
        self.onFailure = onFailure
        aligner = AudioAligner(sampleRate: sampleRate)

        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: fragmentSeconds, preferredTimescale: 600)
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = transform

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        guard let format else { throw CocoaError(.featureUnsupported) }
        audioFormat = format
        audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aac(description))
        audioInput.expectsMediaDataInRealTime = true

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw CocoaError(.featureUnsupported) }
        writer.add(videoInput)
        writer.add(audioInput)
    }

    /// The best AAC bit rate up to 256 kbps that the encoder takes for this input.
    private static func aac(_ source: AudioStreamBasicDescription) -> [String: Any] {
        var source = source
        let rate = min(source.mSampleRate, 48000)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: Int(source.mChannelsPerFrame),
        ]
        if let input = AVAudioFormat(streamDescription: &source),
           let output = AVAudioFormat(settings: settings),
           let rates = AVAudioConverter(from: input, to: output)?.applicableEncodeBitRates,
           let best = rates.map(\.intValue).filter({ $0 <= audioBitRate }).max() {
            settings[AVEncoderBitRateKey] = best
        }
        return settings
    }

    /// Call on `queue`.
    func appendVideo(_ sample: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(Self.queue))
        guard state == .waiting || state == .writing else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if state == .waiting {
            guard writer.startWriting() else { return fail() }
            writer.startSession(atSourceTime: time)
            start = time
            end = time
            state = .writing
            for (block, time) in pending { write(block, at: time) }
            pending = []
        }
        guard writer.status == .writing else { return fail() }
        // A frame the encoder has no room for is dropped: the others keep their own times.
        guard videoInput.isReadyForMoreMediaData else { return }
        guard videoInput.append(sample) else { return fail() }
        let duration = CMSampleBufferGetDuration(sample)
        end = time + (duration.isNumeric ? duration : CMTime(value: 1, timescale: 30))
    }

    /// From any thread; never waits for the encoder. `hostTime` is that of the first sample.
    func appendAudio(_ block: Block, hostTime: UInt64?) {
        Self.queue.async { [self] in
            let time = hostTime.map {
                CMSyncConvertTime(CMClockMakeHostTimeFromSystemUnits($0), from: CMClockGetHostTimeClock(), to: clock)
            }
            switch state {
            case .waiting:
                pending.append((block, time))
                if pending.count > maxPendingBlocks { pending.removeFirst() }
            case .writing, .ending: write(block, at: time)
            case .done: break
            }
        }
    }

    private func write(_ block: Block, at time: CMTime?) {
        // Checked before aligning: a block skipped here leaves a gap the next one fills.
        guard writer.status == .writing, audioInput.isReadyForMoreMediaData else { return }
        let position = aligner.frames
        let samples = aligner.align(block, at: time.flatMap { $0.isNumeric ? ($0 - start).seconds : nil })
        guard let buffer = sampleBuffer(samples, position: position) else { return }
        if !audioInput.append(buffer) { fail() }
    }

    private func sampleBuffer(_ block: Block, position: Int) -> CMSampleBuffer? {
        let frames = block.first?.count ?? 0
        guard frames > 0 else { return nil }
        var samples = [Float](repeating: 0, count: frames * channels)
        for c in 0..<channels {
            for i in 0..<frames { samples[i * channels + c] = block[c][i] }
        }
        let bytes = samples.count * MemoryLayout<Float>.size
        var data: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &data
        )
        guard let data, samples.withUnsafeBytes({
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data, offsetIntoDestination: 0, dataLength: bytes)
        }) == noErr else { return nil }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: audioFormat, sampleCount: frames,
            presentationTimeStamp: start + CMTime(value: CMTimeValue(position), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer
        )
        return buffer
    }

    private func fail() {
        guard state != .done else { return }
        videoLog.error("write video: \(String(describing: self.writer.error))")
        state = .done
        onFailure()
    }

    /// Closes the file. False when not even one frame reached it.
    func finish(waitForAudio: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            Self.queue.async { [self] in
                switch state {
                case .waiting:
                    state = .done
                    continuation.resume(returning: false)
                case .writing:
                    state = .ending
                    Self.queue.asyncAfter(deadline: .now() + (waitForAudio ? audioTail : 0)) { [self] in close(continuation) }
                case .ending, .done:
                    // A failed write: the fragments already on disk are what there is.
                    continuation.resume(returning: true)
                }
            }
        }
    }

    private func close(_ continuation: CheckedContinuation<Bool, Never>) {
        guard state == .ending, writer.status == .writing else {
            state = .done
            return continuation.resume(returning: true)
        }
        state = .done
        writer.endSession(atSourceTime: end)
        videoInput.markAsFinished()
        audioInput.markAsFinished()
        writer.finishWriting { [self] in
            if writer.status != .completed { videoLog.error("finish video: \(String(describing: self.writer.error))") }
            continuation.resume(returning: true)
        }
    }
}
