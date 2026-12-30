import Foundation

let headerBytes = 44
/// WAV stores its size in 32 bits: 4 GB, over 4 hours of 24-bit stereo at 48 kHz.
private let maxDataBytes = Int(UInt32.max) - 36

public struct WavFormat: Equatable, Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let bitDepth: Int

    public init(sampleRate: Int, channels: Int, bitDepth: Int) {
        precondition(bitDepth == 16 || bitDepth == 24, "bitDepth must be 16 or 24")
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitDepth = bitDepth
    }

    public var bytesPerFrame: Int { channels * bitDepth / 8 }
    public var maxFrames: Int { maxDataBytes / bytesPerFrame }

    fileprivate func header(dataSize: Int) -> Data {
        var data = Data()
        func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        put(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16))
        put(UInt16(1)) // PCM
        put(UInt16(channels))
        put(UInt32(sampleRate))
        put(UInt32(sampleRate * bytesPerFrame))
        put(UInt16(bytesPerFrame))
        put(UInt16(bitDepth))
        data.append(contentsOf: Array("data".utf8))
        put(UInt32(dataSize))
        return data
    }
}

/// A finished recording on disk.
public struct Take: Equatable, Sendable {
    public let url: URL
    public let frames: Int
    public let format: WavFormat

    public var seconds: Double { Double(frames) / Double(format.sampleRate) }
    public var bytes: Int { headerBytes + frames * format.bytesPerFrame }
}

/// Streams PCM to a WAV file. `close()` writes the real size in the header.
public final class WavWriter {
    public let url: URL
    public let format: WavFormat
    public let maxFrames: Int
    public private(set) var framesWritten = 0
    private let handle: FileHandle

    public init(url: URL, format: WavFormat, maxFrames: Int? = nil) throws {
        self.url = url
        self.format = format
        self.maxFrames = min(maxFrames ?? format.maxFrames, format.maxFrames)
        try format.header(dataSize: 0).write(to: url)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    public var bytesWritten: Int { headerBytes + framesWritten * format.bytesPerFrame }

    public var isFull: Bool { framesWritten >= maxFrames }

    /// Interleaves and writes the block, up to the frames that fit.
    public func write(_ block: Block) throws {
        let frames = min(block.first?.count ?? 0, maxFrames - framesWritten)
        guard frames > 0 else { return }
        let bytes = format.bitDepth / 8
        let scale: Float = format.bitDepth == 16 ? 32767 : 8_388_607
        var data = Data(capacity: frames * format.bytesPerFrame)
        for i in 0..<frames {
            for c in 0..<format.channels {
                let value = Int32((min(1, max(-1, block[c][i])) * scale).rounded())
                for b in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * Int32(b)))) }
            }
        }
        try handle.write(contentsOf: data)
        framesWritten += frames
    }

    public func close() throws -> Take {
        defer { try? handle.close() }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: format.header(dataSize: framesWritten * format.bytesPerFrame))
        return Take(url: url, frames: framesWritten, format: format)
    }
}

/// Reads back a file made by `WavWriter`, or nil when it holds no audio.
/// If the app died while recording, the header still says 0 bytes: it is rebuilt from the file size.
public func restoreTake(_ url: URL) throws -> Take? {
    let handle = try FileHandle(forUpdating: url)
    defer { try? handle.close() }
    let length = Int(try handle.seekToEnd())
    guard length > headerBytes else { return nil }
    try handle.seek(toOffset: 0)
    guard let header = try handle.read(upToCount: headerBytes), header.count == headerBytes else { return nil }
    func number(_ offset: Int, _ size: Int) -> Int {
        (0..<size).reduce(0) { $0 | Int(header[header.startIndex + offset + $1]) << (8 * $1) }
    }
    let (channels, sampleRate, bitDepth) = (number(22, 2), number(24, 4), number(34, 2))
    guard header.prefix(4) == Data("RIFF".utf8), (1...2).contains(channels), sampleRate > 0,
          bitDepth == 16 || bitDepth == 24 else { return nil }
    let format = WavFormat(sampleRate: sampleRate, channels: channels, bitDepth: bitDepth)
    let frames = min((length - headerBytes) / format.bytesPerFrame, format.maxFrames)
    guard frames > 0 else { return nil }
    let dataSize = frames * format.bytesPerFrame
    if number(40, 4) != dataSize {
        let written = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
        try handle.truncate(atOffset: UInt64(headerBytes + dataSize))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: format.header(dataSize: dataSize))
        // A repair must not make an old take look like the newest one.
        if let written { try? FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: url.path) }
    }
    return Take(url: url, frames: frames, format: format)
}

/// A file name that no other take has, even when two start in the same second.
public func newTakeURL(in folder: URL, stamp: String, type: String = "wav") -> URL {
    var url = folder.appending(path: "grabacion-\(stamp).\(type)")
    var number = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = folder.appending(path: "grabacion-\(stamp)-\(number).\(type)")
        number += 1
    }
    return url
}

/// By write time: the name has the local time, which a clock or time zone change can move back.
public func newestFirst(_ files: [URL]) -> [URL] {
    func written(_ url: URL) -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.modificationDate] as? Date ?? .distantPast
    }
    return files.map { ($0, written($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
}
