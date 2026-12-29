import Foundation

private let locale = Locale(identifier: "es_UY")

private func oneDecimal(_ value: Double) -> String { String(format: "%.1f", locale: locale, value) }

public func gainText(_ db: Double) -> String { "\(db < 0 ? "−" : "+")\(oneDecimal(abs(db))) dB" }

public func dbText(_ linear: Double) -> String {
    let db = linearToDb(linear)
    return db <= -120 ? "−∞" : oneDecimal(db).replacingOccurrences(of: "-", with: "−")
}

public func timeText(_ seconds: Double) -> String {
    let s = Int(seconds)
    return s < 3600
        ? String(format: "%02d:%02d", s / 60, s % 60)
        : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
}

public func roughTime(_ seconds: Double) -> String {
    let minutes = max(0, Int(seconds / 60))
    return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
}

public func savedText(bytes: Int) -> String { "\(bytes / 1_048_576) MB guardados" }

public func sendingText(bytesPerSecond: Int) -> String {
    "Enviando \(oneDecimal(Double(bytesPerSecond) * 8 / 1_000_000)) Mbps"
}

extension WavFormat {
    public var rateText: String {
        sampleRate % 1000 == 0 ? "\(sampleRate / 1000) kHz" : "\(oneDecimal(Double(sampleRate) / 1000)) kHz"
    }

    public var channelsText: String { channels == 2 ? "estéreo" : "mono" }
}

extension Take {
    public var summary: String {
        "\(timeText(seconds)), \(format.rateText), \(format.channelsText), \(format.bitDepth)-bit, "
            + "\(oneDecimal(Double(bytes) / 1_048_576)) MB"
    }
}
