import Foundation
import Testing
@testable import GrabacionCore

private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
}

private func record(_ url: URL, bits: Int, maxFrames: Int? = nil, _ block: Block) throws -> [UInt8] {
    let format = WavFormat(sampleRate: 48000, channels: block.count, bitDepth: bits)
    let writer = try WavWriter(url: url, format: format, maxFrames: maxFrames)
    try writer.write(block)
    let take = try writer.close()
    let bytes = [UInt8](try Data(contentsOf: url))
    #expect(take.bytes == bytes.count)
    return bytes
}

private func number(_ bytes: [UInt8], _ offset: Int, _ size: Int) -> Int {
    (0..<size).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
}

@Test func writesAValidHeaderAndInterleavesStereo() throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let bytes = try record(url, bits: 16, [[1, 0], [0, -0.5]])
    #expect(String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF")
    #expect(String(decoding: bytes[8..<16], as: UTF8.self) == "WAVEfmt ")
    #expect(String(decoding: bytes[36..<40], as: UTF8.self) == "data")
    #expect(bytes.count == 52)
    let fields: [(offset: Int, size: Int, value: Int)] = [
        (4, 4, 44), (16, 4, 16), (20, 2, 1), (22, 2, 2), (24, 4, 48000), (28, 4, 192_000), (32, 2, 4), (34, 2, 16),
    ]
    for field in fields { #expect(number(bytes, field.offset, field.size) == field.value) }
    #expect(number(bytes, 40, 4) == 8)
    let samples = stride(from: 44, to: 52, by: 2).map { Int16(truncatingIfNeeded: number(bytes, $0, 2)) }
    #expect(samples == [32767, 0, 0, -16384])
}

@Test func encodes24BitLittleEndianAndStopsAtTheMaximum() throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let data = Array(try record(url, bits: 24, [[1, -1]]).suffix(6))
    #expect(data == [0xFF, 0xFF, 0x7F, 0x01, 0x00, 0x80])
    let capped = try record(url, bits: 16, maxFrames: 3, [[0.1, 0.1, 0.1, 0.1, 0.1]])
    #expect(capped.count == 44 + 6)
}

@Test func restoresAFinishedTakeAndRepairsOneCutByACrash() throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let whole = try record(url, bits: 24, [[0.1, 0.1, 0.1], [0.2, 0.2, 0.2]])
    let take = try #require(try restoreTake(url))
    #expect(take.frames == 3)
    #expect(take.format == WavFormat(sampleRate: 48000, channels: 2, bitDepth: 24))
    #expect([UInt8](try Data(contentsOf: url)) == whole)

    // Killed while recording: size still zero and half a frame at the end.
    var cut = whole + [1, 2, 3, 4]
    cut.replaceSubrange(40..<44, with: [0, 0, 0, 0])
    try Data(cut).write(to: url)
    #expect(try restoreTake(url)?.frames == 3)
    #expect([UInt8](try Data(contentsOf: url)) == whole)
}

@Test func doesNotRestoreFilesWithoutAudio() throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    for content in [Data(), Data(count: 100), Data(try record(url, bits: 16, [[]]))] {
        try content.write(to: url)
        #expect(try restoreTake(url) == nil)
    }
}

@Test func onlyThe4GBOfTheFormatLimitATake() throws {
    #expect(abs(Double(WavFormat(sampleRate: 48000, channels: 2, bitDepth: 16).maxFrames) / 48000 / 3600 - 6.2) < 0.05)
    // Five hours, past the 2 GB of a signed size. Sparse: takes no disk.
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    _ = try record(url, bits: 16, [[0], [0]])
    let bytes = 5 * 3600 * 48000 * 4
    let handle = try FileHandle(forUpdating: url)
    try handle.truncate(atOffset: UInt64(44 + bytes))
    try handle.close()
    #expect(try restoreTake(url)?.seconds == 5 * 3600)
    let header = try #require(try FileHandle(forReadingFrom: url).read(upToCount: 44))
    #expect(number([UInt8](header), 40, 4) == bytes)
}

@Test func ordersTakesByWriteTimeAndNeverRepeatsAName() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func create(_ stamp: String, written: TimeInterval) throws -> URL {
        let url = newTakeURL(in: folder, stamp: stamp)
        try Data().write(to: url)
        let date = Date(timeIntervalSince1970: written)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return url
    }
    let first = try create("20261227-235959", written: 1000)
    let second = try create("20261227-235959", written: 2000)
    #expect(second.lastPathComponent == "grabacion-20261227-235959-2.wav")
    let afterClockMovedBack = try create("20261227-225959", written: 3000)
    #expect(newestFirst([first, afterClockMovedBack, second]) == [afterClockMovedBack, second, first])
}

@Test func videoNamesNeverRepeatEither() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = newTakeURL(in: folder, stamp: "1", type: "mov")
    #expect(first.lastPathComponent == "grabacion-1.mov")
    try Data().write(to: first)
    #expect(newTakeURL(in: folder, stamp: "1", type: "mov").lastPathComponent == "grabacion-1-2.mov")
}
