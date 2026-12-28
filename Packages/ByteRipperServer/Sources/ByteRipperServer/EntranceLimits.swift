import Foundation
import HTTPService
import ServerAuth
import ServerSite

/// What the public entrance lets one sender and one account take, and all of
/// them together. An account's limits are its own whatever number of tokens it
/// has, and nothing a stranger does at its address counts against it.
///
/// Kept in memory, in tables of bounded size: a restart starts them anew. What
/// an account used of its day, and the limits an administrator may change, are
/// the `EntranceBook`'s.
final class EntranceLimits: HTTPGate, @unchecked Sendable {
    struct Sizes: Equatable {
        /// Requests without a token of ours, from one address in a minute.
        var strangers = 30
        /// Requests to the site's open routes and those without a session, from
        /// one address in a minute, and of one account that is signed in.
        var visits = 60
        var session = 60
        /// Its calls of the site at once, and what it reads there in a day. Of
        /// its own, since the day's bytes do not close the site.
        var siteHeld = 4
        var siteBytes = 100 << 20
        /// Calls of one account from their headers to the end of their
        /// answers. An app reads from as many threads as its Mac has cores,
        /// and a released one takes a refusal for a failure: the calls beyond
        /// `working` wait for their turn, and only those beyond this are refused.
        var held = 32
        /// Those of them whose route runs, and the seconds others wait for that.
        var working = 8
        var turn: TimeInterval = 10
        /// Bytes of answers in memory, of all accounts and of one.
        var memory = 256 << 20
        var accountMemory = 64 << 20
        /// Code indexes asked for at once: one not made yet is made then.
        var indexes = 2
        /// The long waits are counted apart: an app holds one of each for as
        /// long as it is open.
        var waits = 4
        /// Calls of all accounts held at once.
        var together = 200
        /// Addresses remembered.
        var addresses = 10_000
    }

    private enum Kind { case call, changes, heartbeat, site }

    private struct Account {
        var minute = Window(length: 60)
        var site = Window(length: 60)
        var held: [Kind: Int] = [:]
        var working = 0
        /// Bytes of answers being made, by what they may come to, and of
        /// those not yet gone.
        var memory = 0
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

    /// How often each address came in the minute.
    private struct Senders {
        private var known: [String: Window] = [:]
        /// Everybody the table has no room for, counted as one.
        private var others = Window(length: 60)
        /// When the full table was last cleared of those whose minute is over.
        private var swept = -TimeInterval.infinity

        mutating func count(_ sender: String, at time: TimeInterval, room: Int) -> Int {
            if known[sender] == nil, known.count >= room {
                // Once a second: a full table is somebody flooding, and the
                // accounts wait on the same lock.
                if time - swept >= 1 {
                    swept = time
                    known = known.filter { time - $0.value.start < $0.value.length }
                }
                if known.count >= room {
                    _ = others.turn(time)
                    others.count += 1
                    return others.count
                }
            }
            var window = known[sender] ?? Window(length: 60)
            _ = window.turn(time)
            window.count += 1
            known[sender] = window
            return window.count
        }
    }

    let sizes: Sizes
    private let book: EntranceBook
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var accounts: [String: Account] = [:]
    private var strangers = Senders(), visitors = Senders()
    private var misplaced: [String: TimeInterval] = [:]
    /// Calls that wait for their turn, the first come first. True is a turn.
    private var line: [Waiting] = []
    private var memory = 0
    private var indexes = 0
    private let log: @Sendable (String) -> Void

    init(_ sizes: Sizes = Sizes(), book: EntranceBook, now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.sizes = sizes
        self.book = book
        self.now = now
        self.log = log
    }

    // MARK: Strangers

    /// Counts a request that brought no token of ours. False once its address
    /// has had its share: it is told to wait, and nothing is logged for it.
    func stranger(from address: String) -> Bool {
        lock.withLock { strangers.count(Self.sender(address), at: now(), room: sizes.addresses) <= sizes.strangers }
    }

    /// Whether a token refused here is told of in the activity: once a day for each.
    func tells(ofToken id: String) -> Bool {
        lock.withLock {
            let time = now()
            if let last = misplaced[id], time - last < 86_400 { return false }
            misplaced[id] = time
            return true
        }
    }

    /// The same for the site, where nobody is known before signing in: a share
    /// of its own, so that a page opened often takes nothing from the app.
    func visitor(from address: String) -> Bool {
        lock.withLock { visitors.count(Self.sender(address), at: now(), room: sizes.addresses) <= sizes.visits }
    }

    /// What was refused before an account was known counts for its address,
    /// and beyond the address's share the log is silent about it. The
    /// authorizer has counted its own refusals.
    func logsRefusal(of request: HTTPRequest, _ error: HTTPError) -> Bool {
        let address = PublicEntrance.client(of: request) ?? ""
        switch error.status {
        // At the site it is a session that has ended.
        case .unauthorized: return !Site.isSite(request)
        // The account's, which has its own lines, or beyond the address's share.
        case .tooManyRequests, .unavailable: return false
        default: return stranger(from: address)
        }
    }

    /// What a route answered is counted for its account and its address, without
    /// a line of its own: a reader asks for much that is not there. A line is
    /// for what went wrong here and for what was forbidden. An account told to
    /// come again later is in its counts.
    func logsAnswer(of request: HTTPRequest, _ status: HTTPStatus) -> Bool {
        switch status {
        case .unavailable: return false
        case .unauthorized, .forbidden: return !Site.isSite(request)
        default: return status.code >= 500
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
        guard let id = request.principal?.account else {
            // An open route is asked for by nobody, and only the site has some.
            guard Site.isOpen(request) else { return HTTPError(.unauthorized, "a token of this server is required") }
            return visitor(from: PublicEntrance.client(of: request) ?? "") ? nil
                : HTTPError(.tooManyRequests, "too many requests: wait a minute")
        }
        var lines: [String] = []
        defer { lines.forEach(log) }
        return lock.withLock {
            let time = now()
            var account = accounts[id] ?? Account()
            defer { accounts[id] = account }
            // An account's refusals: a line for the first in a minute, and one
            // with their number once the minute is over.
            let before = account.refused.count, since = account.refused.start
            if account.refused.turn(time), before > 1 {
                lines.append("account \(HTTPServer.loggable(id)): \(before) requests refused in the minute from \(Date().addingTimeInterval(since - time).ISO8601Format())")
            }
            guard let (why, refusal) = admit(request, of: id, to: &account, at: time) else { return nil }
            book.count(id, token: request.principal?.id ?? "") { $0.refuse(why) }
            account.refused.count += 1
            if account.refused.count == 1 {
                lines.append("account \(HTTPServer.loggable(id)): refused, \(refusal.message)")
            }
            return refusal
        }
    }

    private func admit(_ request: HTTPRequest, of id: String, to account: inout Account,
                       at time: TimeInterval) -> (EntranceBook.Refusal, HTTPError)? {
        let kind = Self.kind(of: request)
        if kind == .site {
            // Refused by a minute of its own alone: whoever has read all of the
            // day comes here to see it.
            _ = account.site.turn(time)
            account.site.count += 1
            let today = book.count(id, token: EntranceBook.site) { $0.requests += 1 }
            guard account.site.count <= sizes.session else {
                return (.requests, HTTPError(.tooManyRequests, "too many requests: wait a minute", retryAfter: account.site.left(time)))
            }
            guard account.held[kind, default: 0] < sizes.siteHeld else {
                return (.held, HTTPError(.tooManyRequests, "too many calls of this account run at once", retryAfter: 5))
            }
            // What is read alone: a person still sees the usage, and can change
            // the password or revoke a token.
            if request.method != "POST", !["usage", "me"].contains(request.segments.last ?? ""),
               today.tokens[EntranceBook.site]?.bytes ?? 0 >= sizes.siteBytes {
                return (.bytes, HTTPError(.tooManyRequests, "this account has read the site's share of the day", retryAfter: book.left))
            }
            account.held[kind, default: 0] += 1
            return nil
        }
        _ = account.minute.turn(time)
        account.minute.count += 1
        let token = request.principal?.id ?? ""
        let today = book.count(id, token: token) { $0.requests += 1 }
        let requests = book.limit(.requests, of: id), bytes = book.limit(.bytes, of: id)
        guard account.minute.count <= requests else {
            return (.requests, HTTPError(.tooManyRequests, "more than \(requests) requests in a minute", retryAfter: account.minute.left(time)))
        }
        guard today.used.bytes < bytes else {
            return (.bytes, HTTPError(.tooManyRequests, "this account has read its \(bytes >> 20) MB of the day", retryAfter: book.left))
        }
        guard account.held[kind, default: 0] < (kind == .call ? sizes.held : sizes.waits) else {
            return (.held, HTTPError(.tooManyRequests, "too many calls of this account run at once", retryAfter: 5))
        }
        // The waits of an open app cost nothing while they wait, and must
        // not keep the calls of others out.
        if kind == .call, accounts.values.reduce(0, { $0 + $1.held[.call, default: 0] }) >= sizes.together {
            return (.together, HTTPError(.unavailable, "the server is busy", retryAfter: 5))
        }
        if Self.isReport(request) {
            let reports = book.limit(.reports, of: id)
            guard today.used.reports < reports else {
                return (.reports, HTTPError(.tooManyRequests, "more than \(reports) reports in a day", retryAfter: book.left))
            }
            book.count(id, token: token) { $0.reports += 1 }
        }
        let held = account.held[kind, default: 0] + 1
        account.held[kind] = held
        if kind == .call, held > today.together { book.count(id, token: token, together: held) }
        return nil
    }

    /// Runs the route when it has a turn and room for its answer. The room is
    /// held until the answer has gone: a client may take an hour over it.
    func serve(_ request: HTTPRequest, _ work: @Sendable () async -> HTTPResponse) async -> HTTPResponse {
        guard let id = request.principal?.account else { return await work() }
        let response: HTTPResponse
        if [.call, .site].contains(Self.kind(of: request)) {
            let need = Need(of: request)
            if await turn(of: id, need) {
                let response = await work()
                finish(need, with: response.body.count, for: id)
                return response
            }
            book.count(id, token: request.principal?.id ?? "") { $0.refuse(.turn) }
            response = .error(HTTPError(.unavailable, "the calls before this one take too long", retryAfter: 5))
        } else {
            response = await work()
        }
        lock.withLock { hold(response.body.count, for: id) }
        return response
    }

    /// What a call takes while its route runs. The answer's size is not known
    /// before, so room is kept for the largest the route gives in use.
    private struct Need {
        let memory: Int
        let makesIndex: Bool

        init(of request: HTTPRequest) {
            let path = request.segments
            makesIndex = path.count == 5 && path[2] == "objects" && path[4] == "index"
            switch path.dropFirst(2).first {
            case "objects" where path.count == 4: memory = 16 << 20   // one whole, or `parts`
            case "objects", "analyses", "guids", "library": memory = 8 << 20
            default: memory = 1 << 20
            }
        }
    }

    private struct Waiting {
        let place = UUID()
        let account: String
        let need: Need
        let turn: CheckedContinuation<Bool, Never>
    }

    private func turn(of id: String, _ need: Need) async -> Bool {
        await withCheckedContinuation { turn in
            let waiting = Waiting(account: id, need: need, turn: turn)
            let started = lock.withLock {
                line.append(waiting)
                return start()
            }
            started.forEach { $0.resume(returning: true) }
            DispatchQueue.global().asyncAfter(deadline: .now() + sizes.turn) { [self] in
                let late = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    line.firstIndex { $0.place == waiting.place }.map { line.remove(at: $0).turn }
                }
                late?.resume(returning: false)
            }
        }
    }

    /// Takes from the line everyone there is a turn and room for now, the
    /// first come first; nobody passes another call of the same account.
    /// Under the lock; the caller resumes them after it.
    private func start() -> [CheckedContinuation<Bool, Never>] {
        var started: [CheckedContinuation<Bool, Never>] = [], held: Set<String> = [], rest: [Waiting] = []
        for waiting in line {
            let id = waiting.account, account = accounts[id] ?? Account(), need = waiting.need
            guard !held.contains(id), account.working < sizes.working,
                  account.memory + need.memory <= sizes.accountMemory, memory + need.memory <= sizes.memory,
                  !need.makesIndex || indexes < sizes.indexes else {
                held.insert(id)
                rest.append(waiting)
                continue
            }
            accounts[id, default: Account()].working += 1
            if need.makesIndex { indexes += 1 }
            hold(need.memory, for: id)
            started.append(waiting.turn)
        }
        line = rest
        return started
    }

    /// The answer takes the place of the room kept for it before anybody who
    /// waits is let in.
    private func finish(_ need: Need, with bytes: Int, for id: String) {
        let started = lock.withLock {
            accounts[id]?.working -= 1
            if need.makesIndex { indexes -= 1 }
            hold(bytes - need.memory, for: id)
            return start()
        }
        started.forEach { $0.resume(returning: true) }
    }

    private func hold(_ bytes: Int, for id: String) {
        accounts[id, default: Account()].memory += bytes
        memory += bytes
    }

    func leave(_ request: HTTPRequest, sent bytes: Int) {
        guard let id = request.principal?.account else { return }
        let kind = Self.kind(of: request)
        book.count(id, token: request.principal?.id ?? "") { $0.bytes += bytes }
        let started = lock.withLock {
            accounts[id]?.held[kind, default: 1] -= 1
            hold(-bytes, for: id)
            return start()
        }
        started.forEach { $0.resume(returning: true) }
    }

    private static func kind(of request: HTTPRequest) -> Kind {
        switch request.segments {
        case ["cas", "v1", "changes"]: return .changes
        case ["cas", "v1", "heartbeat"]: return .heartbeat
        case let path where path.first == "site": return .site
        default: return .call
        }
    }

    private static func isReport(_ request: HTTPRequest) -> Bool {
        request.method == "POST" && request.segments == ["ghidra", "v1", "issues"]
    }
}
