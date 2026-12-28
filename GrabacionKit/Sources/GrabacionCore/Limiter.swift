import Foundation

/// Stereo-linked peak limiter with a hard ceiling clamp. Works in place.
public struct Limiter: Sendable {
    private let threshold: Float
    private let attack: Double
    private let release: Double
    private var gain = 1.0

    public init(sampleRate: Double, thresholdDb: Double = -1, attackMs: Double = 0.5, releaseMs: Double = 80) {
        threshold = Float(dbToLinear(thresholdDb))
        attack = 1 - exp(-1 / (attackMs * 0.001 * sampleRate))
        release = 1 - exp(-1 / (releaseMs * 0.001 * sampleRate))
    }

    public mutating func reset() { gain = 1 }

    /// Returns the maximum gain reduction applied in this block, in dB (0 = none).
    public mutating func process(_ block: inout Block) -> Double {
        var minGain = 1.0
        for i in 0..<(block.first?.count ?? 0) {
            var peak: Float = 0
            for c in block.indices { peak = max(peak, abs(block[c][i])) }
            let target = peak > threshold ? Double(threshold / peak) : 1
            gain += (target - gain) * (target < gain ? attack : release)
            minGain = min(minGain, gain)
            for c in block.indices {
                block[c][i] = min(threshold, max(-threshold, Float(Double(block[c][i]) * gain)))
            }
        }
        return minGain < 1 ? -20 * log10(minGain) : 0
    }
}
