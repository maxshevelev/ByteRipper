import XCTest
@testable import CodeAnalysis

/// The streams against a simulated relay, a second at a time.
final class HeartbeatStreamsTests: XCTestCase {
    /// Runs `seconds` of a connection and counts how often the server is found
    /// lost. `hears` says whether a stream `age` seconds old brings a beat at `now`.
    private func losses(seconds: Int, streams: inout HeartbeatStreams, open most: inout Int,
                        hears: (_ age: Int, _ now: Int) -> Bool) -> Int {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var watch = HeartbeatWatch()
        watch.connected(at: start)
        var born = [streams.open(at: start): 0]
        var lost = 0
        for second in 0..<seconds {
            let now = start.addingTimeInterval(Double(second))
            for (id, birth) in born.sorted(by: { $0.key < $1.key }) where born[id] != nil && hears(second - birth, second) {
                let beat = streams.beat(on: id, at: now)
                if beat.counts { watch.beat(at: now) }
                if let gone = beat.cancel { born[gone] = nil }
            }
            let step = streams.tick(at: now)
            if let id = step.open { born[id] = second }
            if let id = step.cancel { born[id] = nil }
            most = max(most, born.count)
            if watch.verdict(at: now) == .lost {
                lost += 1
                watch.connected(at: now)
            }
        }
        return lost
    }

    func testAStreamThatDiesWithoutAWordIsReplacedBeforeTheServerIsLost() {
        var streams = HeartbeatStreams(), most = 0
        // Three beats, then silence, on every stream.
        XCTAssertEqual(losses(seconds: 600, streams: &streams, open: &most) { age, _ in [0, 5, 10].contains(age) }, 0)
        XCTAssertEqual(most, 2)
    }

    func testARelayThatHoldsBeatsBackLosesNothing() {
        var streams = HeartbeatStreams(), most = 0
        // A stream's beats come together, every 12 s.
        XCTAssertEqual(losses(seconds: 600, streams: &streams, open: &most) { age, _ in age > 0 && age % 12 == 0 }, 0)
        XCTAssertEqual(most, 2)
    }

    func testASilentServerIsStillLost() {
        var streams = HeartbeatStreams(), most = 0
        XCTAssertGreaterThan(losses(seconds: 120, streams: &streams, open: &most) { _, now in now <= 20 && now % 5 == 0 }, 0)
        XCTAssertEqual(most, 2)
    }

    /// A second stream that brings nothing is let go, and the next waits longer each time.
    func testASecondStreamInVainIsTriedLaterEachTime() {
        var streams = HeartbeatStreams()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = streams.open(at: start)
        var opened: [Int] = [], cancelled: [Int] = []
        for second in 0..<260 {
            let step = streams.tick(at: start.addingTimeInterval(Double(second)))
            if step.open != nil { opened.append(second) }
            if step.cancel != nil { cancelled.append(second) }
        }
        XCTAssertEqual(opened, [7, 35, 71, 123, 203])
        XCTAssertEqual(cancelled, [27, 55, 91, 143, 223])
    }

    func testABeatOfAStreamLetGoDoesNotCount() {
        var streams = HeartbeatStreams()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let first = streams.open(at: start)
        let late = start.addingTimeInterval(HeartbeatWatch.doubtfulAfter)
        XCTAssertFalse(streams.isHeard(at: late))
        guard let second = streams.tick(at: late).open else { return XCTFail("no second stream") }
        let taken = streams.beat(on: second, at: late)
        XCTAssertTrue(taken.counts)
        XCTAssertEqual(taken.cancel, first)
        XCTAssertTrue(streams.isHeard(at: late))
        XCTAssertFalse(streams.beat(on: first, at: late).counts)
        XCTAssertFalse(streams.ended(first, at: late), "another stands in its place")
        XCTAssertTrue(streams.ended(second, at: late))
        XCTAssertTrue(streams.isHeard(at: late), "it was heard just now, though no stream is open")
        XCTAssertFalse(streams.isHeard(at: late.addingTimeInterval(HeartbeatWatch.doubtfulAfter)))
    }

    /// The server is back after a long silence, and the stream opened into it
    /// stays dead: a second is opened at once, not after the pause of before.
    func testAServerBackAfterALongSilenceIsNotLostAgain() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        func losses(tellingOfTheConnection tells: Bool) -> Int {
            var streams = HeartbeatStreams(), watch = HeartbeatWatch()
            let old = streams.open(at: start)
            var born: [Int: Int] = [:], lost = 0
            for second in 0..<200 {
                let now = start.addingTimeInterval(Double(second))
                if second == 95 {
                    watch.connected(at: now)
                    if tells { streams.connected() }
                }
                // Only streams opened since the server is back bring beats.
                for (id, birth) in born where id != old && birth >= 95 && (second - birth) % 5 == 0 {
                    if streams.beat(on: id, at: now).counts { watch.beat(at: now) }
                }
                let step = streams.tick(at: now)
                if let id = step.open { born[id] = second }
                if let id = step.cancel { born[id] = nil }
                if second >= 95, watch.verdict(at: now) == .lost { lost += 1; watch.connected(at: now) }
            }
            return lost
        }
        XCTAssertEqual(losses(tellingOfTheConnection: true), 0)
        XCTAssertGreaterThan(losses(tellingOfTheConnection: false), 0, "the case needs what it tests")
    }

    /// A stream that dies is replaced before the silence is a doubt.
    func testAReplacedStreamIsNoDoubt() {
        var streams = HeartbeatStreams()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = streams.open(at: start)
        XCTAssertNotNil(streams.tick(at: start.addingTimeInterval(HeartbeatWatch.doubtfulAfter - 1)).open)
    }

    /// The first ends while a second is being tried: that one stands in its place.
    func testTheSecondStandsInForAFirstThatEnds() {
        var streams = HeartbeatStreams()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let first = streams.open(at: start)
        let late = start.addingTimeInterval(HeartbeatWatch.doubtfulAfter)
        guard let second = streams.tick(at: late).open else { return XCTFail("no second stream") }
        XCTAssertFalse(streams.ended(first, at: late))
        XCTAssertTrue(streams.beat(on: second, at: late).counts)
        XCTAssertTrue(streams.ended(second, at: late))
    }

    func testWhatPassesByItself() {
        for status in [429, 502, 503, 504] {
            XCTAssertTrue(RemoteStore.Failure.refused(status: status, message: "", rights: []).isPassing, "\(status)")
        }
        XCTAssertTrue(RemoteStore.Failure.unreachable("").isPassing)
        for status in [401, 403, 404, 500] {
            XCTAssertFalse(RemoteStore.Failure.refused(status: status, message: "", rights: []).isPassing, "\(status)")
        }
        XCTAssertFalse(RemoteStore.Failure.unexpected("").isPassing)
    }
}
