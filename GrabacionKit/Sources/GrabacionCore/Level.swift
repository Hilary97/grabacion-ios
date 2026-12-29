import Foundation

// Level decisions: gain range, auto gain, meter scale and advice.
// Same rules as the web and Android apps.

public let gainRange = -12.0...36.0
/// Above this the console is sending too little and the noise comes up with it.
public let highGainDb = 24.0
public let clipLevel = 0.999
private let silenceDb = -60.0
private let zoneLowDb = -12.0
private let zoneHighDb = -6.0
private let targetPeakDb = -9.0

public func clampGain(_ db: Double) -> Double {
    db.isNaN ? 0 : min(gainRange.upperBound, max(gainRange.lowerBound, db))
}

/// Gain that brings a measured linear peak to the target, or nil for silence.
/// Rounds down to 0.5 dB so the peak never lands above the target.
public func autoGain(peak: Double) -> Double? {
    let peakDb = linearToDb(peak)
    guard peakDb > silenceDb else { return nil }
    return clampGain(((targetPeakDb - peakDb) * 2 + 1e-6).rounded(.down) / 2)
}

/// Position on the meter, 0...1. The top 24 dB take 60% of the height: the level gets set there.
public func meterPosition(_ db: Double) -> Double {
    if db <= -60 { return 0 }
    if db >= 0 { return 1 }
    return db < -24 ? (db + 60) / 36 * 0.4 : 0.4 + (db + 24) / 24 * 0.6
}

/// A linear peak louder than the zone where the level should be.
public func isAboveGoodZone(_ peak: Double) -> Bool { linearToDb(peak) > zoneHighDb }

public struct LevelStatus: Equatable, Sendable {
    public enum Kind: Sendable { case silent, low, good, high }

    public let kind: Kind
    public let label: String
    public let advice: String

    public init(_ kind: Kind, _ label: String, _ advice: String) {
        self.kind = kind
        self.label = label
        self.advice = advice
    }
}

public func levelStatus(inputDb: Double, outputDb: Double, inputClip: Bool, outputClip: Bool) -> LevelStatus {
    if inputClip {
        return .init(.high, "Muy alto", "La consola está saturando. Bajá el nivel en la consola: desde la app no se arregla.")
    }
    if outputClip {
        return .init(.high, "Muy alto", "La grabación está saturando. Bajá la ganancia o prendé el limitador.")
    }
    if outputDb <= silenceDb {
        return .init(.silent, "Sin señal", "Mandá audio desde la consola.")
    }
    if outputDb < zoneLowDb {
        return .init(.low, "Bajo", inputDb < targetPeakDb - highGainDb
            ? "La consola manda poco nivel. Subilo primero ahí."
            : "Subí la ganancia o tocá Ajustar nivel.")
    }
    if outputDb <= zoneHighDb {
        return .init(.good, "Bien", "Los picos están en la zona justa.")
    }
    return .init(.high, "Muy alto", inputDb > zoneHighDb
        ? "Bajá un poco el nivel en la consola."
        : "Bajá un poco la ganancia en la app.")
}
