import Testing
@testable import GrabacionCore

private func history() -> LevelHistory { LevelHistory(sampleRate: 100, seconds: 1, slicesPerSecond: 10) }

private func flat(_ value: Float, _ frames: Int) -> Block { [[Float](repeating: value, count: frames)] }

@Test func historyKeepsOnePeakPerSliceAcrossBlocks() {
    var h = history()
    h.append(flat(0.25, 7))
    #expect(h.peaks.isEmpty)
    h.append([[0.1, -0.5, 0.1, 0.1, 0.1, 0.1, 0.1], [0, 0, 0, 0, 0, 0, 0.75]])
    #expect(h.peaks == [0.5])
    h.append(flat(0, 6))
    #expect(h.peaks == [0.5, 0.75])
    #expect(h.total == 2)
}

@Test func historyIsBoundedAndKeepsTheLatestOldestFirst() {
    var h = history()
    for i in 1...25 { h.append(flat(Float(i) / 100, 10)) }
    #expect(h.capacity == 10)
    #expect(h.peaks == (16...25).map { Float($0) / 100 })
    #expect(h.total == 25)
}

@Test func historyResetForgetsEvenThePartialSlice() {
    var h = history()
    h.append(flat(0.9, 15))
    h.reset()
    h.append(flat(0.1, 10))
    #expect(h.peaks == [0.1])
    #expect(h.total == 1)
}

@Test func chainFillsTheHistoryWithTheProcessedAudio() {
    var chain = SignalChain(sampleRate: 100, gainDb: 20, limiterEnabled: false)
    var block = flat(0.05, 10)
    _ = chain.process(&block)
    #expect(chain.history.peaks.count == 1)
    #expect(abs(chain.history.peaks[0] - 0.5) < 0.001)
}

@Test func onlyPeaksOverTheGoodZoneAreTooHigh() {
    #expect(!isAboveGoodZone(dbToLinear(-6.1)))
    #expect(isAboveGoodZone(dbToLinear(-5.9)))
    #expect(!isAboveGoodZone(0))
}

@Test func proofTextsShowOnlyWhatWasMeasured() {
    #expect(savedText(bytes: 228_589_568) == "218 MB guardados")
    #expect(savedText(bytes: 44) == "0 MB guardados")
    #expect(sendingText(bytesPerSecond: 387_500) == "Enviando 3,1 Mbps")
    #expect(sendingText(bytesPerSecond: 0) == "Enviando 0,0 Mbps")
}
