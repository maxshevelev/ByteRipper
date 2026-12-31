import Foundation

/// The one or two heartbeat streams a client listens on, and which of them to
/// open or let go. Pure: the caller opens the streams and tells what they did.
///
/// A way through a relay can die without a word. Waiting on such a stream until
/// its request times out would find the server lost again and again while it
/// answers everything else, so a second one is opened beside a stream on which
/// a beat is late. The first is let go only once the second is heard: a relay
/// that holds beats back holds the new stream's back too, and restarting the
/// stream would then never hear one.
public struct HeartbeatStreams: Sendable {
    /// The pause after a second stream that brought nothing, longer each time:
    /// a server counts the streams of an account.
    static let firstPause: TimeInterval = 8
    static let longestPause: TimeInterval = 60
    /// A little before the late beat is a doubt (`HeartbeatWatch.doubtfulAfter`),
    /// so that a stream replaced in time shows nothing.
    static let secondAfter: TimeInterval = 7

    private struct Stream {
        let id: Int
        /// The last beat on it, or the moment it was opened.
        var quietSince: Date
    }

    private var first: Stream?
    private var second: Stream?
    private var lastID = 0
    private var lastBeat: Date?
    private var noSecondBefore: Date?
    private var pause = firstPause

    public init() {}

    private init(lastID: Int) { self.lastID = lastID }

    /// The caller opens a stream where there is none; its number.
    public mutating func open(at now: Date) -> Int {
        lastID += 1
        first = Stream(id: lastID, quietSince: now)
        return lastID
    }

    /// The caller gives every stream up. The numbers go on.
    public mutating func closeAll() {
        self = HeartbeatStreams(lastID: lastID)
    }

    /// The server was just reached: what the silence before it made of the
    /// pause is over, and a second stream may be opened at once.
    public mutating func connected() {
        noSecondBefore = nil
        pause = Self.firstPause
    }

    /// Each second: the number of a second stream to open now, and that of one to cancel.
    public mutating func tick(at now: Date) -> (open: Int?, cancel: Int?) {
        if let second {
            guard now.timeIntervalSince(second.quietSince) >= HeartbeatWatch.lostAfter else { return (nil, nil) }
            dropSecond(at: now)
            return (nil, second.id)
        }
        guard let first, now.timeIntervalSince(first.quietSince) >= Self.secondAfter,
              noSecondBefore.map({ now >= $0 }) ?? true else { return (nil, nil) }
        lastID += 1
        second = Stream(id: lastID, quietSince: now)
        return (lastID, nil)
    }

    /// A beat on stream `id`: whether it counts — one of a stream let go does
    /// not — and the number of the stream to cancel, now that this one is heard.
    public mutating func beat(on id: Int, at now: Date) -> (counts: Bool, cancel: Int?) {
        if id == second?.id {
            let quiet = first?.id
            first = second
            first?.quietSince = now
            lastBeat = now
            second = nil
            pause = Self.firstPause
            return (true, quiet)
        }
        guard id == first?.id else { return (false, nil) }
        first?.quietSince = now
        lastBeat = now
        // Only late: a relay may hold beats back and hand them over together.
        let spare = second?.id
        if spare != nil { dropSecond(at: now) }
        return (true, spare)
    }

    /// Stream `id` ended by itself: whether none is left, and the caller opens another.
    public mutating func ended(_ id: Int, at now: Date) -> Bool {
        if id == second?.id {
            dropSecond(at: now)
            return false
        }
        guard id == first?.id else { return false }
        first = second
        second = nil
        return first == nil
    }

    /// Whether the server was heard just now, whatever became of the stream
    /// since: a relay may cut that and a poll together.
    public func isHeard(at now: Date) -> Bool {
        lastBeat.map { now.timeIntervalSince($0) < HeartbeatWatch.doubtfulAfter } ?? false
    }

    private mutating func dropSecond(at now: Date) {
        second = nil
        noSecondBefore = now.addingTimeInterval(pause)
        pause = min(pause * 2, Self.longestPause)
    }
}
