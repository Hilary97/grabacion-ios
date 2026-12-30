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

/// When the take started, from its name.
public func takeDateText(_ name: String) -> String {
    let stamp = /^grabacion-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})\d{2}/
    guard let match = name.firstMatch(of: stamp) else { return name }
    let (_, year, month, day, hour, minute) = match.output
    return "\(day)/\(month)/\(year), \(hour):\(minute)"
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
