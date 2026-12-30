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

private func restored(_ name: String, in folder: URL, frames: Int = 1) throws -> Take {
    try #require(try restoreTake(try record(name, in: folder, frames: frames, written: 1000)))
}

@Test func readsTheDateFromTheName() throws {
    try withFolder { folder in
        for name in ["grabacion-20261227-235910.wav", "grabacion-20261227-235910-2.wav"] {
            let take = try restored(name, in: folder)
            #expect(take.dateText == "27/12/2026, 23:59")
            #expect(take.title == nil)
            #expect(take.heading == "27/12/2026, 23:59")
        }
    }
}

@Test func renamingKeepsTheAudioTheDateAndThePlace() throws {
    try withFolder { folder in
        let original = try restored("grabacion-20261227-235928.wav", in: folder, frames: 4)
        let audio = try Data(contentsOf: original.url)
        let created = try #require(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 27, hour: 23, minute: 59)))
        try FileManager.default.setAttributes([.creationDate: created, .modificationDate: created + 90],
                                              ofItemAtPath: original.url.path)
        let newer = try record("newer.wav", in: folder, frames: 1, written: created.timeIntervalSince1970 + 200)

        let renamed = try renameTake(original, to: " Zamba de mi esperanza ")
        #expect(renamed.url.lastPathComponent == "Zamba de mi esperanza.wav")
        #expect(renamed.title == "Zamba de mi esperanza")
        #expect(renamed.heading == "Zamba de mi esperanza")
        #expect(renamed.dateText == "27/12/2026, 23:59")
        #expect(!FileManager.default.fileExists(atPath: original.url.path))
        #expect(try Data(contentsOf: renamed.url) == audio)
        #expect(restoreTakes([renamed.url, newer]).map(\.url) == [newer, renamed.url])
    }
}

@Test func renamingNeverReplacesAnotherTake() throws {
    try withFolder { folder in
        let first = try renameTake(try restored("a.wav", in: folder, frames: 1), to: "Tema")
        let second = try renameTake(try restored("b.wav", in: folder, frames: 2), to: "Tema")
        #expect([first, second].map(\.url.lastPathComponent) == ["Tema.wav", "Tema 2.wav"])
        #expect(try restoreTake(first.url)?.frames == 1)
        #expect(try restoreTake(second.url)?.frames == 2)
        #expect(try renameTake(first, to: "Tema") == first)
    }
}

@Test func aFailedRenameLeavesTheTakeAsItWas() throws {
    try withFolder { folder in
        let take = try restored("a.wav", in: folder)
        #expect(throws: (any Error).self) { try renameTake(take, to: "  ") }
        #expect(FileManager.default.fileExists(atPath: take.url.path))
        try FileManager.default.removeItem(at: take.url)
        #expect(throws: (any Error).self) { try renameTake(take, to: "Tema") }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "Tema.wav").path))
    }
}

@Test func titlesBecomeValidFileNames() {
    #expect(cleanTitle("AC/DC - T.N.T.") == "AC-DC - T.N.T")
    #expect(cleanTitle("¿Qué será,\nserá") == "¿Qué será, será")
    #expect(cleanTitle("..tema.WAV") == "tema")
    #expect(cleanTitle(" . ") == "")
    #expect(cleanTitle(String(repeating: "ñ", count: 300)) == String(repeating: "ñ", count: 100))
    #expect(cleanTitle(String(repeating: "🎸", count: 80)) == String(repeating: "🎸", count: 50))
}

@Test func countsTheTakesAndTheSpaceTheyUse() {
    #expect(libraryText(count: 1, bytes: 1_572_864) == "1 grabación, 1,5 MB")
    #expect(libraryText(count: 2, bytes: 125_829_120) == "2 grabaciones, 120 MB")
    #expect(libraryText(count: 3, bytes: 2_684_354_560) == "3 grabaciones, 2,5 GB")
}
