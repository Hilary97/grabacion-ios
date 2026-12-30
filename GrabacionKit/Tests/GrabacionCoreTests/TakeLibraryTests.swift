import Foundation
import Testing
@testable import GrabacionCore

private func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

private func record(_ name: String, in folder: URL, frames: Int, written: TimeInterval) throws -> URL {
    let url = folder.appending(path: name)
    let writer = try WavWriter(url: url, format: WavFormat(sampleRate: 48000, channels: 1, bitDepth: 16))
    try writer.write([[Float](repeating: 0.1, count: frames)])
    _ = try writer.close()
    let date = Date(timeIntervalSince1970: written)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    return url
}

@Test func restoresEveryTakeNewestFirst() throws {
    try withFolder { folder in
        let old = try record("old.wav", in: folder, frames: 1, written: 1000)
        let new = try record("new.wav", in: folder, frames: 3, written: 3000)
        let middle = try record("middle.wav", in: folder, frames: 2, written: 2000)
        let takes = restoreTakes([old, new, middle])
        #expect(takes.map(\.url) == [new, middle, old])
        #expect(takes.map(\.frames) == [3, 2, 1])
    }
}

@Test func skipsWhatItCannotReadAndOnlyDeletesFilesWithoutAudio() throws {
    try withFolder { folder in
        let good = try record("good.wav", in: folder, frames: 2, written: 1000)
        let empty = try record("empty.wav", in: folder, frames: 0, written: 2000)
        let unknown = folder.appending(path: "unknown.wav")
        try Data(count: 100).write(to: unknown)
        let unreadable = folder.appending(path: "folder.wav")
        try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        var failed: [URL] = []
        let takes = restoreTakes([empty, unreadable, unknown, good]) { url, _ in failed.append(url) }
        #expect(takes.map(\.url) == [good])
        #expect(failed == [unreadable])
        let exists = [good, empty, unknown, unreadable].map { FileManager.default.fileExists(atPath: $0.path) }
        #expect(exists == [true, false, true, true])
    }
}

@Test func repairingATakeKeepsItsPlace() throws {
    try withFolder { folder in
        let old = try record("old.wav", in: folder, frames: 4, written: 1000)
        // A block cut by a full disk.
        try (Data(contentsOf: old) + Data(count: 6)).write(to: old)
        let date = Date(timeIntervalSince1970: 1000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: old.path)
        let new = try record("new.wav", in: folder, frames: 4, written: 2000)
        for _ in 0..<2 { #expect(restoreTakes([old, new]).map(\.url) == [new, old]) }
    }
}

@Test func readsTheDateFromTheName() {
    #expect(takeDateText("grabacion-20261227-235910.wav") == "27/12/2026, 23:59")
    #expect(takeDateText("grabacion-20261227-235910-2.wav") == "27/12/2026, 23:59")
    #expect(takeDateText("otra.wav") == "otra.wav")
}

@Test func countsTheTakesAndTheSpaceTheyUse() {
    #expect(libraryText(count: 1, bytes: 1_572_864) == "1 grabación, 1,5 MB")
    #expect(libraryText(count: 2, bytes: 125_829_120) == "2 grabaciones, 120 MB")
    #expect(libraryText(count: 3, bytes: 2_684_354_560) == "3 grabaciones, 2,5 GB")
}
