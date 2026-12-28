import Foundation

public let streamAudioBitRate = 128_000
private let reconnectSeconds = 120.0

/// What was pasted: a full address carries both, anything else is only the secret.
public func splitPasted(_ text: String) -> (server: String?, secret: String) {
    let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = parts.first else { return (nil, "") }
    let lower = first.lowercased()
    guard lower.hasPrefix("rtmp://") || lower.hasPrefix("rtmps://") else { return (nil, parts.joined()) }
    if parts.count > 1 { return (first, parts.dropFirst().joined()) }
    // scheme://host/application/secret, where the secret may hold more slashes.
    let pieces = first.split(separator: "/", maxSplits: 4, omittingEmptySubsequences: false)
    guard pieces.count == 5, !pieces[4].isEmpty else { return (first, "") }
    return (pieces[0..<4].joined(separator: "/") + "/", String(pieces[4]))
}

public func isStreamServer(_ address: String) -> Bool {
    guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), let host = url.host() else { return false }
    return ["rtmp", "rtmps"].contains(scheme) && !host.isEmpty && url.path().count > 1
}

/// Seconds to wait before the next attempt, or nil when it is time to give up.
public func retryDelay(attempt: Int, elapsed: Double) -> Double? {
    elapsed < reconnectSeconds ? min(10, pow(2, Double(min(attempt, 8)))) : nil
}

/// Decides the video bit rate from what is still waiting to be sent, once per second.
public struct BitRateController: Sendable {
    public let maximum: Int
    public let minimum: Int
    public private(set) var bitRate: Int
    /// Too much is waiting: only audio is added until it drains.
    public private(set) var dropsVideo = false
    /// The connection is not going to recover by itself.
    public private(set) var stalled = false
    private var previousQueue = 0
    private var calm = 0
    private var silent = 0

    public init(maximum: Int) {
        self.maximum = maximum
        minimum = maximum / 5
        bitRate = maximum
    }

    /// Small cuts on the way back are not worth a warning.
    public var isWeak: Bool { dropsVideo || bitRate < maximum * 7 / 10 }

    /// A new connection starts with an empty queue but keeps the rate.
    public mutating func restart() {
        dropsVideo = false
        stalled = false
        previousQueue = 0
        calm = 0
        silent = 0
    }

    public mutating func update(queuedBytes: Int, sentBytesPerSecond: Int) {
        let seconds = Double(queuedBytes) * 8 / Double(bitRate + streamAudioBitRate)
        // A queue that is already draining needs no further cut.
        if seconds > 1, queuedBytes >= previousQueue * 9 / 10 {
            let measured = sentBytesPerSecond * 8 - streamAudioBitRate
            bitRate = max(minimum, min(bitRate * 7 / 10, measured))
        }
        if seconds > 2.5 { dropsVideo = true } else if seconds < 0.5 { dropsVideo = false }
        calm = seconds < 0.25 ? calm + 1 : 0
        if calm == 5 {
            bitRate = min(maximum, bitRate + maximum / 10)
            calm = 0
        }
        silent = queuedBytes > 0 && sentBytesPerSecond == 0 ? silent + 1 : 0
        // More than 8 s of video at full rate: memory must not keep growing.
        stalled = silent >= 8 || queuedBytes > maximum
        previousQueue = queuedBytes
    }
}
