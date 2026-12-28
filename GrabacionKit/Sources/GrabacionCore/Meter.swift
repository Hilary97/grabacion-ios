import Foundation

// dBFS metering helpers.

/// Planar audio: one array of samples per channel, all the same length.
public typealias Block = [[Float]]

public func dbToLinear(_ db: Double) -> Double { pow(10, db / 20) }

public func linearToDb(_ linear: Double) -> Double { linear > 0 ? 20 * log10(linear) : -.infinity }

public func blockPeak(_ channel: [Float]) -> Double {
    var peak: Float = 0
    for sample in channel { peak = max(peak, abs(sample)) }
    return Double(peak)
}

public func blockRms(_ block: Block) -> Double {
    var sum = 0.0
    var count = 0
    for channel in block {
        for sample in channel { sum += Double(sample) * Double(sample) }
        count += channel.count
    }
    return count == 0 ? 0 : (sum / Double(count)).squareRoot()
}
