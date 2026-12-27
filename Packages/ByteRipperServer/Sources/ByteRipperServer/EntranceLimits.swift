import Foundation
import HTTPService

/// What the public entrance lets one sender and one account take, and all of
/// them together. An account's limits are its own whatever number of tokens it
/// has, and nothing a stranger does at its address counts against it.
///
/// Kept in memory, in tables of bounded size: a restart starts them anew.
final class EntranceLimits: HTTPGate, @unchecked Sendable {
    struct Sizes: Equatable {
        /// Requests without a token of ours, from one address in a minute.
        var strangers = 30
        /// Requests of one account in a minute.
        var requests = 1200
        /// Calls of one account from their headers to the end of their
        /// answers. An app reads from as many threads as its Mac has cores,
        /// and a released one takes a refusal for a failure: the calls beyond
        /// `working` wait for their turn, and only those beyond this are refused.
        var held = 32
        /// Those of them whose route runs, and the seconds others wait for that.
        var working = 8
        var turn: TimeInterval = 10
        /// The long waits are counted apart: an app holds one of each for as
        /// long as it is open.
        var waits = 4
        /// Calls of all accounts held at once.
        var together = 200
        /// Bytes answered to one account in a day.
        var bytes = 500 << 20
        /// Reports of one account in a day.
        var reports = 20
        /// Addresses remembered.
        var addresses = 10_000
    }

    private enum Kind { case call, changes, heartbeat }

    private struct Account {
        var minute = Window(length: 60)
        var day = Window(length: 86_400)
        var reports = 0
        var bytes = 0
        var held: [Kind: Int] = [:]
        var working = 0
        /// Those who wait for a turn, the first come first. True is a turn.
        var line: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []
        var refused = Window(length: 60)
    }

    /// A stretch of time that begins with the first thing counted in it.
    private struct Window {
        let length: TimeInterval
        var start = -TimeInterval.infinity
        var count = 0

        /// Whether a new stretch began.
        mutating func turn(_ now: TimeInterval) -> Bool {
            guard now - start >= length else { return false }
            start = now
            count = 0
            return true
        }
        func left(_ now: TimeInterval) -> Int { max(1, Int((start + length - now).rounded(.up))) }
    }

    let sizes: Sizes
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var accounts: [String: Account] = [:]
    private var strangers: [String: Window] = [:]
    /// Everybody the table has no room for, counted as one.
    private var others = Window(length: 60)
    /// When the full table was last cleared of those whose minute is over.
    private var swept = -TimeInterval.infinity
    private let log: @Sendable (String) -> Void

    init(_ sizes: Sizes = Sizes(), now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.sizes = sizes
        self.now = now
        self.log = log
    }

    // MARK: Strangers

    /// Counts a request that brought no token of ours. False once its address
    /// has had its share: it is told to wait, and nothing is logged for it.
    func stranger(from address: String) -> Bool {
        lock.withLock {
            let time = now(), sender = Self.sender(address)
            if strangers[sender] == nil, strangers.count >= sizes.addresses {
                // Once a second: a full table is somebody flooding, and the
                // accounts wait on the same lock.
                if time - swept >= 1 {
                    swept = time
                    strangers = strangers.filter { time - $0.value.start < $0.value.length }
                }
                if strangers.count >= sizes.addresses {
                    _ = others.turn(time)
                    others.count += 1
                    return others.count <= sizes.strangers
                }
            }
            var window = strangers[sender] ?? Window(length: 60)
            _ = window.turn(time)
            window.count += 1
            strangers[sender] = window
            return window.count <= sizes.strangers
        }
    }

    /// What was refused before an account was known counts for its address,
    /// and beyond the address's share the log is silent about it. The
    /// authorizer has counted its own refusals.
    func logsRefusal(of request: HTTPRequest, _ error: HTTPError) -> Bool {
        let address = PublicEntrance.client(of: request) ?? ""
        switch error.status {
        case .unauthorized: return true
        // The account's, which has its own lines, or beyond the address's share.
        case .tooManyRequests, .unavailable: return false
        default: return stranger(from: address)
        }
    }

    /// One sender: an IPv4 address, also one written as IPv6, or the /64 a
    /// line at home is given.
    static func sender(_ address: String) -> String {
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return address }
        let bytes = withUnsafeBytes(of: v6) { Array($0) }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return bytes[12...].map(String.init).joined(separator: ".")
        }
        return bytes[0..<8].map { String(format: "%02x", $0) }.joined() + "/64"
    }

    // MARK: Accounts

    func enter(_ request: HTTPRequest) -> HTTPError? {
        guard let id = request.principal?.account else { return HTTPError(.unauthorized, "a token of this server is required") }
        var lines: [String] = []
        defer { lines.forEach(log) }
        return lock.withLock {
            let time = now()
            var account = accounts[id] ?? Account()
            defer { accounts[id] = account }
            // An account's refusals: a line for the first in a minute, and one
            // with their number once the minute is over.
            let before = account.refused.count
            if account.refused.turn(time), before > 1 {
                lines.append("account \(HTTPServer.loggable(id)): \(before) requests refused in a minute")
            }
            guard let refusal = admit(request, to: &account, at: time) else { return nil }
            account.refused.count += 1
            if account.refused.count == 1 {
                lines.append("account \(HTTPServer.loggable(id)): refused, \(refusal.message)")
            }
            return refusal
        }
    }

    private func admit(_ request: HTTPRequest, to account: inout Account, at time: TimeInterval) -> HTTPError? {
        let kind = Self.kind(of: request)
        _ = account.minute.turn(time)
        if account.day.turn(time) { (account.bytes, account.reports) = (0, 0) }
        account.minute.count += 1
        guard account.minute.count <= sizes.requests else {
            return HTTPError(.tooManyRequests, "more than \(sizes.requests) requests in a minute", retryAfter: account.minute.left(time))
        }
        guard account.bytes < sizes.bytes else {
            return HTTPError(.tooManyRequests, "this account has read its \(sizes.bytes >> 20) MB of the day", retryAfter: account.day.left(time))
        }
        guard account.held[kind, default: 0] < (kind == .call ? sizes.held : sizes.waits) else {
            return HTTPError(.tooManyRequests, "too many calls of this account run at once", retryAfter: 5)
        }
        // The waits of an open app cost nothing while they wait, and must
        // not keep the calls of others out.
        if kind == .call, accounts.values.reduce(0, { $0 + $1.held[.call, default: 0] }) >= sizes.together {
            return HTTPError(.unavailable, "the server is busy", retryAfter: 5)
        }
        if Self.isReport(request) {
            guard account.reports < sizes.reports else {
                return HTTPError(.tooManyRequests, "more than \(sizes.reports) reports in a day", retryAfter: account.day.left(time))
            }
            account.reports += 1
        }
        account.held[kind, default: 0] += 1
        return nil
    }

    /// One of the account's `working` turns, waited for in the order they came.
    func serve(_ request: HTTPRequest, _ work: @Sendable () async -> HTTPResponse) async -> HTTPResponse {
        guard let id = request.principal?.account, Self.kind(of: request) == .call else { return await work() }
        guard await turn(of: id) else {
            return .error(HTTPError(.unavailable, "this account's other calls take too long", retryAfter: 5))
        }
        let response = await work()
        let next = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard accounts[id]?.line.isEmpty == false else {
                accounts[id]?.working -= 1
                return nil
            }
            return accounts[id]?.line.removeFirst().turn   // the turn goes on to them
        }
        next?.resume(returning: true)
        return response
    }

    private func turn(of id: String) async -> Bool {
        let place = UUID()
        return await withCheckedContinuation { turn in
            let free = lock.withLock {
                guard accounts[id, default: Account()].working >= sizes.working else {
                    accounts[id, default: Account()].working += 1
                    return true
                }
                accounts[id]?.line.append((place, turn))
                return false
            }
            if free { return turn.resume(returning: true) }
            DispatchQueue.global().asyncAfter(deadline: .now() + sizes.turn) { [self] in
                let late = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    guard let index = accounts[id]?.line.firstIndex(where: { $0.id == place }) else { return nil }
                    return accounts[id]?.line.remove(at: index).turn
                }
                late?.resume(returning: false)
            }
        }
    }

    func leave(_ request: HTTPRequest, sent bytes: Int) {
        guard let id = request.principal?.account else { return }
        let kind = Self.kind(of: request)
        lock.withLock {
            accounts[id]?.held[kind, default: 1] -= 1
            accounts[id]?.bytes += bytes
        }
    }

    private static func kind(of request: HTTPRequest) -> Kind {
        switch request.segments {
        case ["cas", "v1", "changes"]: return .changes
        case ["cas", "v1", "heartbeat"]: return .heartbeat
        default: return .call
        }
    }

    private static func isReport(_ request: HTTPRequest) -> Bool {
        request.method == "POST" && request.segments == ["ghidra", "v1", "issues"]
    }
}
