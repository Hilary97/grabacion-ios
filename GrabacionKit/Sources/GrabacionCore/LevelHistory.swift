/// Peaks of the last seconds, one per slice of audio. Fixed size: appending never allocates.
public struct LevelHistory: Sendable {
    private let sliceFrames: Int
    private var ring: [Float]
    private var next = 0
    private var filled = 0
    private var peak: Float = 0
    private var frames = 0
    /// Slices closed since the last reset: tells a reader whether there is something new.
    public private(set) var total = 0

    public init(sampleRate: Double, seconds: Int = 30, slicesPerSecond: Int = 10) {
        sliceFrames = max(1, Int(sampleRate) / slicesPerSecond)
        ring = [Float](repeating: 0, count: seconds * slicesPerSecond)
    }

    public var capacity: Int { ring.count }

    /// Linear peaks, oldest first.
    public var peaks: [Float] {
        filled < ring.count ? Array(ring[..<filled]) : Array(ring[next...] + ring[..<next])
    }

    public mutating func append(_ block: Block) {
        let count = block.first?.count ?? 0
        var offset = 0
        while offset < count {
            let taken = min(count - offset, sliceFrames - frames)
            for channel in block {
                for i in offset..<offset + taken { peak = max(peak, abs(channel[i])) }
            }
            offset += taken
            frames += taken
            if frames == sliceFrames { close() }
        }
    }

    public mutating func reset() {
        (next, filled, total, frames, peak) = (0, 0, 0, 0, 0)
    }

    private mutating func close() {
        ring[next] = peak
        next = (next + 1) % ring.count
        filled = min(filled + 1, ring.count)
        total += 1
        (frames, peak) = (0, 0)
    }
}
