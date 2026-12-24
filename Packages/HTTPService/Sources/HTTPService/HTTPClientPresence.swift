import Foundation

/// Whether the client of a request that is being answered has gone. The
/// connection is watched from the first question on, and is then closed after
/// the answer: what was read to watch it is no next request.
public final class HTTPClientPresence: @unchecked Sendable {
    private let lock = NSLock()
    private var watching = false
    private var gone = false
    private let watch: @Sendable (HTTPClientPresence) -> Void

    init(watch: @escaping @Sendable (HTTPClientPresence) -> Void) { self.watch = watch }

    /// True once the connection failed or the client ended its side of it.
    public func isGone() -> Bool {
        lock.lock()
        let begins = !watching
        watching = true
        let gone = self.gone
        lock.unlock()
        if begins { watch(self) }
        return gone
    }

    var isWatched: Bool {
        lock.lock()
        defer { lock.unlock() }
        return watching
    }

    func markGone() {
        lock.lock()
        gone = true
        lock.unlock()
    }
}
