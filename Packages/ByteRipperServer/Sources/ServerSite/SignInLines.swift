import Foundation

/// What the log says of the sign-ins: the first of a minute as it was, and
/// with the next minute's first how many there were, so that nobody fills the
/// log by trying.
final class SignInLines: @unchecked Sendable {
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var minutes: [String: (start: TimeInterval, count: Int)] = [:]

    init(now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }) { self.now = now }

    func count(_ kind: String, _ line: String) -> [String] {
        lock.withLock {
            let time = now()
            if let minute = minutes[kind], (0..<60).contains(time - minute.start) {
                minutes[kind]?.count += 1
                return []
            }
            let before = minutes[kind]
            minutes[kind] = (time, 1)
            guard let before, before.count > 1 else { return [line] }
            return ["\(kind) in the minute from \(Date(timeIntervalSince1970: before.start).ISO8601Format()): \(before.count)", line]
        }
    }
}
