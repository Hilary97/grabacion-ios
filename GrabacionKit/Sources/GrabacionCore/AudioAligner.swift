/// Past this the audio stalled or piled up: silence or a cut puts it back in place at once.
private let jumpSeconds = 0.04
/// Under this the difference is timing jitter.
private let toleranceSeconds = 0.005
/// Frames per repeated or skipped one while following the input's clock. Too few to be heard.
private let framesPerCorrection = 1000

/// Keeps a gapless audio track on the video's clock: the input counts samples with its own,
/// and after an hour both can be far apart.
public struct AudioAligner: Sendable {
    private let sampleRate: Double
    /// Frames returned so far: the next one plays at `frames / sampleRate`.
    public private(set) var frames = 0

    public init(sampleRate: Double) { self.sampleRate = sampleRate }

    /// `time` is when the first sample was heard, in seconds from the start of the video,
    /// or nil when unknown. Returns the samples to append after the previous ones.
    public mutating func align(_ block: Block, at time: Double?) -> Block {
        let count = block.first?.count ?? 0
        let error = time.map { Int(($0 * sampleRate).rounded()) - frames } ?? 0
        let result: Block
        if frames == 0 || abs(error) > Int(jumpSeconds * sampleRate) {
            result = block.map {
                error >= 0 ? [Float](repeating: 0, count: error) + $0 : Array($0.dropFirst(-error))
            }
        } else if abs(error) > Int(toleranceSeconds * sampleRate) {
            let limit = max(1, count / framesPerCorrection)
            let change = min(limit, max(-limit, error))
            result = block.map { Self.resized($0, to: count + change) }
        } else {
            result = block
        }
        frames += result.first?.count ?? 0
        return result
    }

    /// Repeats or skips samples spread over the block.
    private static func resized(_ channel: [Float], to count: Int) -> [Float] {
        (0..<count).map { channel[$0 * channel.count / count] }
    }
}
