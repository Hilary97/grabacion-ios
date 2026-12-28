import Testing
@testable import GrabacionCore

@Test func aPastedFullAddressIsSplitIntoServerAndSecret() {
    let full = splitPasted("  rtmps://live-api-s.facebook.com:443/rtmp/FB-12?s_bl=1&a=x/y \n")
    #expect(full.server == "rtmps://live-api-s.facebook.com:443/rtmp/")
    #expect(full.secret == "FB-12?s_bl=1&a=x/y")

    let pair = splitPasted("rtmp://host/app/\nabc123")
    #expect(pair.server == "rtmp://host/app/" && pair.secret == "abc123")
}

@Test func aPlainSecretOrABareServerKeepTheOtherFieldAlone() {
    let secret = splitPasted(" FB-12?a=b\n")
    #expect(secret.server == nil && secret.secret == "FB-12?a=b")
    let server = splitPasted("rtmps://host:443/rtmp/")
    #expect(server.server == "rtmps://host:443/rtmp/" && server.secret.isEmpty)
    #expect(splitPasted("  ").secret.isEmpty)
}

@Test(arguments: [
    ("rtmps://live-api-s.facebook.com:443/rtmp/", true), ("rtmp://10.0.0.2/live", true),
    ("https://facebook.com/rtmp/", false), ("rtmps://host", false), ("rtmps:///rtmp/", false), ("", false),
])
func onlyRtmpAddressesWithAnApplicationAreServers(address: String, valid: Bool) {
    #expect(isStreamServer(address) == valid)
}

@Test func reconnectingBacksOffAndGivesUpOnlyAfterTwoMinutes() {
    #expect((0..<6).map { retryDelay(attempt: $0, elapsed: 0) } == [1, 2, 4, 8, 10, 10])
    #expect(retryDelay(attempt: 100, elapsed: 119) == 10)
    #expect(retryDelay(attempt: 3, elapsed: 120) == nil)
}

/// Bytes that take `seconds` to send at the current rate, audio included.
private func queued(_ seconds: Double, _ rate: BitRateController) -> Int {
    Int(seconds * Double(rate.bitRate + streamAudioBitRate) / 8)
}

@Test func aGrowingQueueLowersTheRateThenDropsVideo() {
    var rate = BitRateController(maximum: 3_000_000)
    rate.update(queuedBytes: queued(0.1, rate), sentBytesPerSecond: 390_000)
    #expect(rate.bitRate == 3_000_000 && !rate.isWeak)

    rate.update(queuedBytes: queued(1.5, rate), sentBytesPerSecond: 250_000)
    #expect(rate.bitRate == 1_872_000 && !rate.dropsVideo && rate.isWeak)

    rate.update(queuedBytes: queued(3, rate), sentBytesPerSecond: 100_000)
    #expect(rate.dropsVideo && rate.bitRate == 672_000)

    for _ in 0..<10 { rate.update(queuedBytes: queued(3, rate), sentBytesPerSecond: 10_000) }
    #expect(rate.bitRate == rate.minimum && rate.minimum == 600_000)
}

@Test func aCalmQueueRecoversInSteps() {
    var rate = BitRateController(maximum: 3_000_000)
    rate.update(queuedBytes: queued(3, rate), sentBytesPerSecond: 100_000)
    let low = rate.bitRate
    rate.update(queuedBytes: 0, sentBytesPerSecond: 100_000)
    #expect(!rate.dropsVideo && rate.bitRate == low)
    for _ in 0..<4 { rate.update(queuedBytes: 0, sentBytesPerSecond: 100_000) }
    #expect(rate.bitRate == low + 300_000 && rate.isWeak)
    for _ in 0..<200 { rate.update(queuedBytes: 0, sentBytesPerSecond: 100_000) }
    #expect(rate.bitRate == 3_000_000 && !rate.isWeak)
}

@Test func aConnectionThatSendsNothingOrPilesUpTooMuchIsStalled() {
    var silent = BitRateController(maximum: 3_000_000)
    for _ in 0..<7 { silent.update(queuedBytes: 1000, sentBytesPerSecond: 0) }
    #expect(!silent.stalled)
    silent.update(queuedBytes: 1000, sentBytesPerSecond: 0)
    #expect(silent.stalled)
    silent.restart()
    #expect(!silent.stalled && !silent.dropsVideo)

    var piled = BitRateController(maximum: 3_000_000)
    piled.update(queuedBytes: 3_000_001, sentBytesPerSecond: 100)
    #expect(piled.stalled)
}
