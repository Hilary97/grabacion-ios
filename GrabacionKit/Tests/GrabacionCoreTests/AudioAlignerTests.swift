import Testing
@testable import GrabacionCore

private let rate = 48000.0

private func tone(_ frames: Int) -> Block { [[Float](repeating: 0.5, count: frames)] }

@Test func firstBlockIsPlacedExactlyOnTheVideoClock() {
    var late = AudioAligner(sampleRate: rate)
    let padded = late.align(tone(4800), at: 0.01)
    #expect(padded[0].count == 5280)
    #expect(padded[0][479] == 0 && padded[0][480] == 0.5)

    var early = AudioAligner(sampleRate: rate)
    #expect(early.align(tone(4800), at: -0.01)[0].count == 4320)

    var before = AudioAligner(sampleRate: rate)
    #expect(before.align(tone(480), at: -1)[0].isEmpty)
    #expect(before.frames == 0)
}

@Test func aPauseBecomesSilenceAndLaterAudioDoesNotMove() {
    var aligner = AudioAligner(sampleRate: rate)
    _ = aligner.align(tone(4800), at: 0)
    let block = aligner.align(tone(4800), at: 5)
    #expect(block[0].count == 5 * 48000 - 4800 + 4800)
    #expect(aligner.frames == 5 * 48000 + 4800)
}

@Test func jitterAndMissingTimesLeaveTheAudioUntouched() {
    var aligner = AudioAligner(sampleRate: rate)
    _ = aligner.align(tone(4800), at: 0)
    #expect(aligner.align(tone(4800), at: 0.102)[0].count == 4800)
    #expect(aligner.align(tone(4800), at: nil)[0].count == 4800)
}

@Test(arguments: [200.0, -200.0])
func clockDriftStaysCorrectedForAnHour(ppm: Double) {
    var aligner = AudioAligner(sampleRate: rate)
    // The console's clock runs off by `ppm`: each 4800 frames take a bit more or less than 0.1 s.
    let step = 0.1 * (1 + ppm / 1e6)
    var worst = 0.0
    for i in 0..<36000 {
        let time = Double(i) * step
        _ = aligner.align(tone(4800), at: time)
        worst = max(worst, abs(Double(aligner.frames) / rate - (time + 0.1)))
    }
    #expect(worst < 0.01)
}
