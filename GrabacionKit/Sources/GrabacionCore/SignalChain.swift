import Foundation

public let measureSeconds = 10
private let gainRampFrames = 1024

/// What happened since the previous `drain()`. Peaks are linear, [left, right].
public struct Readings: Sendable {
    public var input = [0.0, 0.0]
    public var output = [0.0, 0.0]
    public var rms = 0.0
    public var reductionDb = 0.0
}

/// Console peaks -> gain -> limiter -> recorded peaks. Not thread safe: the caller locks.
public struct SignalChain: Sendable {
    private let sampleRate: Double
    private var limiter: Limiter
    private var appliedGain: Double
    private var measurement: (frames: Int, peak: Double)?
    private var readings = Readings()

    /// What came out in the last seconds.
    public var history: LevelHistory
    public var gainDb: Double
    public var limiterEnabled: Bool {
        didSet { if !limiterEnabled { limiter.reset() } }
    }

    public init(sampleRate: Double, gainDb: Double, limiterEnabled: Bool) {
        self.sampleRate = sampleRate
        self.gainDb = gainDb
        self.limiterEnabled = limiterEnabled
        limiter = Limiter(sampleRate: sampleRate)
        history = LevelHistory(sampleRate: sampleRate)
        appliedGain = dbToLinear(gainDb)
    }

    /// Seconds left while measuring, nil otherwise.
    public var measureSecondsLeft: Int? {
        measurement.map { Int((Double(measureSeconds) - Double($0.frames) / sampleRate).rounded(.up)) }
    }

    public mutating func startMeasure() { measurement = (0, 0) }

    public mutating func cancelMeasure() { measurement = nil }

    /// Processes the block in place. Returns the measured peak when a measurement ends here.
    public mutating func process(_ block: inout Block) -> Double? {
        guard let frames = block.first?.count, frames > 0 else { return nil }
        // Measured before touching it: this is what the console sends.
        let measured = measure(Self.track(&readings.input, block), frames)
        applyGain(&block, frames)
        if limiterEnabled { readings.reductionDb = max(readings.reductionDb, limiter.process(&block)) }
        _ = Self.track(&readings.output, block)
        history.append(block)
        readings.rms = blockRms(block)
        return measured
    }

    public mutating func drain() -> Readings {
        defer { readings = Readings(rms: readings.rms) }
        return readings
    }

    private static func track(_ peaks: inout [Double], _ block: Block) -> Double {
        let left = blockPeak(block[0])
        // A mono input drives both bars.
        let right = block.count > 1 ? blockPeak(block[1]) : left
        peaks = [max(peaks[0], left), max(peaks[1], right)]
        return max(left, right)
    }

    private mutating func measure(_ peak: Double, _ frames: Int) -> Double? {
        guard var m = measurement else { return nil }
        m = (m.frames + frames, max(m.peak, peak))
        let done = Double(m.frames) >= Double(measureSeconds) * sampleRate
        measurement = done ? nil : m
        return done ? m.peak : nil
    }

    /// Ramps from the previous gain so a change never clicks in the recording.
    private mutating func applyGain(_ block: inout Block, _ frames: Int) {
        let from = appliedGain
        let to = dbToLinear(gainDb)
        appliedGain = to
        if from == 1, to == 1 { return }
        let ramp = min(gainRampFrames, frames)
        for c in block.indices {
            for i in 0..<frames {
                let gain = i < ramp ? from + (to - from) * Double(i + 1) / Double(ramp) : to
                block[c][i] = Float(Double(block[c][i]) * gain)
            }
        }
    }
}
