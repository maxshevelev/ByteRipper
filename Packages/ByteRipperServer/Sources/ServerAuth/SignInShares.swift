import Foundation
import HTTPService

/// How many failed sign-ins an address and a login may have. An attempt is
/// counted as failed before its password is looked at and given back when it
/// was right: any number of attempts at once has no more than the share.
///
/// In memory, in tables of bounded size. A login nobody has is counted as any
/// other, so that a refusal does not say which logins there are.
final class SignInShares: @unchecked Sendable {
    /// Who tries: a browser the login was signed in from before is counted by
    /// itself alone, so that no stranger keeps the login's owner out of it.
    enum Who {
        case stranger(address: String, login: String)
        case browser(String)
        case change(account: String, address: String)
        /// The password was right. Counted for good, so that whoever has an
        /// account does not sign in without end.
        case right(account: String)
        /// A token made or given a new secret.
        case token(account: String)
    }

    struct Reservation { fileprivate let counted: [(table: Table, key: String, starts: [TimeInterval])] }

    fileprivate enum Table: String { case addresses, logins, browsers, changes, right, tokens }

    private struct Share {
        var windows: [(start: TimeInterval, count: Int)]
    }

    private let limits: SiteLimits
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var shares: [Table: [String: Share]] = [:]
    /// When a full table was last cleared of those whose time is over.
    private var swept: [Table: TimeInterval] = [:]
    /// Everybody a full table has no room for, counted as one. No address, login
    /// or hash is empty.
    private static let others = ""

    init(_ limits: SiteLimits, now: @escaping @Sendable () -> TimeInterval) {
        self.limits = limits
        self.now = now
    }

    private func bounds(_ table: Table) -> [(length: TimeInterval, most: Int)] {
        switch table {
        case .addresses: return [(60, limits.addressMinute), (3600, limits.addressHour)]
        case .logins: return [(3600, limits.loginHour)]
        case .browsers: return [(3600, limits.browserHour)]
        case .changes: return [(3600, limits.changeHour)]
        case .right: return [(3600, limits.rightHour)]
        case .tokens: return [(86400, limits.tokensDay)]
        }
    }

    /// Counts an attempt, or refuses it and counts nothing.
    func reserve(_ who: Who) throws -> Reservation {
        let keys: [(Table, String)]
        switch who {
        case .stranger(let address, let login): keys = [(.addresses, address), (.logins, login)]
        case .browser(let browser): keys = [(.browsers, browser)]
        case .change(let account, let address): keys = [(.addresses, address), (.changes, account)]
        case .right(let account): keys = [(.right, account)]
        case .token(let account): keys = [(.tokens, account)]
        }
        return try lock.withLock {
            let time = now()
            var places: [(Table, String, Share)] = [], wait = 0.0
            for (table, key) in keys {
                let (key, share) = place(table, key, time)
                places.append((table, key, share))
                for (window, bound) in zip(share.windows, bounds(table)) where window.count >= bound.most {
                    wait = max(wait, window.start + bound.length - time)
                }
            }
            guard wait <= 0 else {
                throw HTTPError(.tooManyRequests, "too many attempts: try again later", retryAfter: max(1, Int(wait.rounded(.up))))
            }
            return Reservation(counted: places.map { table, key, share in
                var share = share
                for index in share.windows.indices { share.windows[index].count += 1 }
                shares[table, default: [:]][key] = share
                return (table, key, share.windows.map(\.start))
            })
        }
    }

    /// The attempt was no failure.
    func giveBack(_ reservation: Reservation) {
        lock.withLock {
            for (table, key, starts) in reservation.counted {
                guard var share = shares[table]?[key] else { continue }
                for index in share.windows.indices where share.windows[index].start == starts[index] {
                    share.windows[index].count -= 1
                }
                shares[table]?[key] = share.windows.allSatisfy { $0.count <= 0 } ? nil : share
            }
        }
    }

    /// The share as it stands now, windows that are over begun anew.
    private func place(_ table: Table, _ key: String, _ time: TimeInterval) -> (String, Share) {
        let bounds = bounds(table)
        var key = key
        if shares[table]?[key] == nil, shares[table, default: [:]].count >= limits.remembered {
            // Once a second: a full table is somebody flooding, and everybody
            // waits on the same lock.
            if time - (swept[table] ?? -.infinity) >= 1 {
                swept[table] = time
                shares[table] = shares[table]?.filter { _, share in
                    zip(share.windows, bounds).contains { time - $0.start < $1.length }
                }
            }
            if shares[table, default: [:]].count >= limits.remembered { key = Self.others }
        }
        let share = shares[table]?[key] ?? Share(windows: bounds.map { _ in (time, 0) })
        return (key, Share(windows: zip(share.windows, bounds).map { window, bound in
            time - window.start < bound.length ? window : (time, 0)
        }))
    }
}

/// The places where a password is hashed: few, as each takes a core for a good
/// part of a second, and one of them never a stranger's.
final class HashPlaces: @unchecked Sendable {
    private struct Waiting {
        let id = UUID()
        let known: Bool
        let turn: CheckedContinuation<Bool, Never>
    }

    private let limits: SiteLimits
    private let lock = NSLock()
    private var line: [Waiting] = []
    private var known = 0, strangers = 0

    init(_ limits: SiteLimits) { self.limits = limits }

    /// Runs `work` off the callers' threads when there is a place for it, or
    /// refuses it untouched.
    func run<T: Sendable>(known isKnown: Bool, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        guard await turn(isKnown) else { throw HTTPError(.unavailable, "the server is busy", retryAfter: 5) }
        defer { leave(isKnown) }
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(with: Result { try work() }) }
        }
    }

    private func turn(_ isKnown: Bool) async -> Bool {
        await withCheckedContinuation { turn in
            let waiting = Waiting(known: isKnown, turn: turn)
            let (full, started) = lock.withLock { () -> (Bool, [Waiting]) in
                line.append(waiting)
                let started = start()
                guard !started.contains(where: { $0.id == waiting.id }),
                      line.filter({ $0.known == isKnown }).count > limits.waiting else { return (false, started) }
                line.removeAll { $0.id == waiting.id }
                return (true, started)
            }
            started.forEach { $0.turn.resume(returning: true) }
            guard !full else { return turn.resume(returning: false) }
            guard !started.contains(where: { $0.id == waiting.id }) else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + limits.wait) { [self] in
                let late = lock.withLock { line.firstIndex { $0.id == waiting.id }.map { line.remove(at: $0) } }
                late?.turn.resume(returning: false)
            }
        }
    }

    private func leave(_ isKnown: Bool) {
        let started = lock.withLock { () -> [Waiting] in
            if isKnown { known -= 1 } else { strangers -= 1 }
            return start()
        }
        started.forEach { $0.turn.resume(returning: true) }
    }

    /// Those there is a place for now, the first come first. Under the lock.
    private func start() -> [Waiting] {
        var started: [Waiting] = []
        line.removeAll { waiting in
            guard known + strangers < limits.hashes, waiting.known || strangers < limits.strangersHashes else { return false }
            if waiting.known { known += 1 } else { strangers += 1 }
            started.append(waiting)
            return true
        }
        return started
    }
}
