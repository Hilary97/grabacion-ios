import Foundation

/// Every take that can be read, newest first. Files that never got any audio are deleted.
public func restoreTakes(_ files: [URL], onError: (URL, Error) -> Void = { _, _ in }) -> [Take] {
    newestFirst(files).compactMap { url in
        do {
            if let take = try restoreTake(url) { return take }
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
            if let size, size <= headerBytes { try FileManager.default.removeItem(at: url) }
        } catch {
            onError(url, error)
        }
        return nil
    }
}

extension Take {
    private var name: String { url.deletingPathExtension().lastPathComponent }
    private var recordedName: (year: Substring, month: Substring, day: Substring, hour: Substring, minute: Substring)? {
        name.wholeMatch(of: /grabacion-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})\d{2}(?:-\d+)?/)
            .map { ($0.1, $0.2, $0.3, $0.4, $0.5) }
    }

    /// Given by the user; nil while the file has the name it was recorded with.
    public var title: String? { recordedName == nil ? name : nil }

    /// When it started. With a title, the file still knows when it was created.
    public var dateText: String {
        if let from = recordedName { return "\(from.day)/\(from.month)/\(from.year), \(from.hour):\(from.minute)" }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let created = attributes?[.creationDate] as? Date else { return "Sin fecha" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd/MM/yyyy, HH:mm"
        return formatter.string(from: created)
    }

    public var heading: String { title ?? dateText }
}

/// File systems take 255 bytes, and the copy may get a number and the extension.
private let maxTitleBytes = 200

/// The title as it can be used in a file name anywhere; empty when nothing is left.
public func cleanTitle(_ text: String) -> String {
    let ends = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
    var title = text.replacing(/[\s\p{Cc}]+/, with: " ").trimmingCharacters(in: .whitespaces)
    title = title.replacing(/\.wav$/.ignoresCase(), with: "").replacing(/[\/\\:*?"<>|]/, with: "-")
    title = title.trimmingCharacters(in: ends)
    while title.utf8.count > maxTitleBytes { title.removeLast() }
    return title.trimmingCharacters(in: ends)
}

/// Gives the file the title as its name, so copies carry it. Never replaces another take.
public func renameTake(_ take: Take, to text: String) throws -> Take {
    let title = cleanTitle(text)
    guard !title.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
    if title == take.title { return take }
    let folder = take.url.deletingLastPathComponent()
    var target = folder.appending(path: "\(title).wav")
    var number = 2
    while FileManager.default.fileExists(atPath: target.path) {
        target = folder.appending(path: "\(title) \(number).wav")
        number += 1
    }
    try FileManager.default.moveItem(at: take.url, to: target)
    return Take(url: target, frames: take.frames, format: take.format)
}

public func libraryText(count: Int, bytes: Int) -> String {
    let mb = Double(bytes) / 1_048_576
    let size = switch mb {
    case 1024...: "\(oneDecimal(mb / 1024)) GB"
    case 10...: "\(Int(mb.rounded())) MB"
    default: "\(oneDecimal(mb)) MB"
    }
    return "\(count) \(count == 1 ? "grabación" : "grabaciones"), \(size)"
}
