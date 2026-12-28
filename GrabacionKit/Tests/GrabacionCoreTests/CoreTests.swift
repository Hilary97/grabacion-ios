import Foundation
import Testing
@testable import GrabacionCore

private func sine(_ frames: Int, _ amp: Double) -> [Float] {
    (0..<frames).map { Float(amp * sin(2 * .pi * 1000 * Double($0) / 48000)) }
}

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { a == b || abs(a - b) <= tolerance }

@Test func convertsAndMeasures() {
    #expect(near(dbToLinear(6), 1.9952623))
    #expect(dbToLinear(-.infinity) == 0)
    #expect(near(linearToDb(0.5), -6.0206, 1e-4))
    #expect(linearToDb(0) == -.infinity)
    #expect(blockPeak([0.1, -0.5]) == 0.5)
    #expect(blockRms([[0.5, -0.5], [0.5, 0.5]]) == 0.5)
    #expect(blockRms([]) == 0)
}

@Test func gainStaysInRangeAndAutoGainAimsAtMinus9() {
    #expect(clampGain(-40) == -12)
    #expect(clampGain(50) == 36)
    #expect(clampGain(7.5) == 7.5)
    #expect(clampGain(.nan) == 0)
    #expect(autoGain(peak: dbToLinear(-20)) == 11)
    #expect(autoGain(peak: dbToLinear(-3)) == -6)
    #expect(autoGain(peak: dbToLinear(-20.3)) == 11)
    #expect(autoGain(peak: dbToLinear(-50)) == 36)
    #expect(autoGain(peak: 0) == nil)
    #expect(autoGain(peak: dbToLinear(-61)) == nil)
}

@Test func meterGivesTheTop24dBMostOfTheScale() {
    for (db, expected) in [(-Double.infinity, 0.0), (-60, 0), (-24, 0.4), (-12, 0.7), (-6, 0.85), (6, 1)] {
        #expect(near(meterPosition(db), expected))
    }
}

@Test func levelStatusClassifiesAndSaysWhereToTurnItDown() {
    func status(_ out: Double, input: Double? = nil, inClip: Bool = false, outClip: Bool = false) -> LevelStatus {
        levelStatus(inputDb: input ?? out, outputDb: out, inputClip: inClip, outputClip: outClip)
    }
    #expect(status(-.infinity).kind == .silent)
    #expect(status(-12.5).kind == .low)
    #expect(status(-12).kind == .good)
    #expect(status(-6).kind == .good)
    #expect(status(-5).kind == .high)
    #expect(status(-1, input: -20).advice.contains("ganancia en la app"))
    #expect(status(-1, input: -2).advice.contains("en la consola"))
    #expect(status(-12, input: 0, inClip: true).advice.contains("consola está saturando"))
    #expect(status(-1, outClip: true).advice.contains("grabación está saturando"))
}

@Test func limiterHoldsTheCeilingAndLinksChannels() {
    var limiter = Limiter(sampleRate: 48000)
    var quiet = [sine(480, 0.2)]
    #expect(limiter.process(&quiet) == 0)
    #expect(quiet == [sine(480, 0.2)])

    var loud = [sine(4800, 2), sine(4800, 0.1)]
    #expect(limiter.process(&loud) > 0)
    #expect(blockPeak(loud[0]) <= dbToLinear(-1) + 1e-4)
    // Skips the attack of the first cycles.
    #expect(blockPeak(Array(loud[1][2400...])) < 0.06)
}

@Test func chainReportsConsoleBeforeGainAndRecordingAfter() {
    var chain = SignalChain(sampleRate: 48000, gainDb: 6, limiterEnabled: true)
    var block: Block = [Array(repeating: 0.1, count: 1024), Array(repeating: 0.2, count: 1024)]
    _ = chain.process(&block)
    let readings = chain.drain()
    #expect(near(readings.input[0], 0.1) && near(readings.input[1], 0.2))
    #expect(near(readings.output[0], 0.19953, 1e-4) && near(readings.output[1], 0.39905, 1e-4))
    #expect(chain.drain().input == [0, 0])
}

@Test func chainRampsGainAndDrivesBothBarsFromMono() {
    var chain = SignalChain(sampleRate: 48000, gainDb: 0, limiterEnabled: false)
    chain.gainDb = 6
    var block: Block = [Array(repeating: 0.1, count: 1024)]
    _ = chain.process(&block)
    #expect(near(Double(block[0][0]), 0.1, 1e-3))
    #expect(near(Double(block[0][1023]), 0.19953, 1e-4))
    #expect(zip(block[0], block[0].dropFirst()).allSatisfy { abs($0 - $1) < 1e-3 })
    let input = chain.drain().input
    #expect(input[0] == input[1])
}

@Test func measurementEndsAfterTenSecondsWithTheHighestPeak() {
    var chain = SignalChain(sampleRate: 1000, gainDb: 20, limiterEnabled: true)
    chain.startMeasure()
    #expect(chain.measureSecondsLeft == 10)
    for second in 0..<9 {
        var block: Block = [Array(repeating: second == 3 ? 0.5 : 0.1, count: 1000)]
        #expect(chain.process(&block) == nil)
    }
    #expect(chain.measureSecondsLeft == 1)
    var last: Block = [Array(repeating: 0.1, count: 1000)]
    #expect(chain.process(&last) == 0.5)
    #expect(chain.measureSecondsLeft == nil)
}

@Test func usbDiagnosisTellsApartTheReasons() {
    #expect(diagnoseUsb(inputs: ["Mixer"], outputs: ["Mixer"]).ok)
    #expect(diagnoseUsb(inputs: [], outputs: ["Mixer"]).title.contains("no manda audio"))
    #expect(diagnoseUsb(inputs: [], outputs: []).title.contains("no ve ninguna entrada USB"))
}

@Test func formatsText() {
    #expect(gainText(-1.5) == "−1,5 dB")
    #expect(gainText(0) == "+0,0 dB")
    #expect(dbText(0) == "−∞")
    #expect(dbText(0.5) == "−6,0")
    #expect(timeText(65) == "01:05")
    #expect(timeText(3725) == "1:02:05")
    #expect(roughTime(59) == "0 min")
    #expect(roughTime(22320) == "6 h 12 min")
}
