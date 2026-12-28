import Foundation
import HTTPService
import ServerAuth
import ServerDatabase
import XCTest
@testable import ByteRipperServer

/// The public entrance's limits, on a clock of the test's own: no server.
final class EntranceLimitsTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now: TimeInterval = 1000
        var lines: [String] = []
    }
    private let clock = Clock()
    private var directory: URL!
    private var database: Database!
    private var book: EntranceBook!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("limits-\(UUID().uuidString)")
        database = try ServerSchema.open(in: directory)
        book = opened()
    }

    override func tearDown() {
        (book, database) = (nil, nil)
        try? FileManager.default.removeItem(at: directory)
    }

    /// The book as a server starting now reads it.
    private func opened() -> EntranceBook {
        EntranceBook(database: database, now: { [clock] in Date(timeIntervalSince1970: clock.now) },
                     log: { [clock] in clock.lines.append($0) })
    }

    private func limits(_ change: (inout EntranceLimits.Sizes) -> Void = { _ in }) -> EntranceLimits {
        var sizes = EntranceLimits.Sizes()
        change(&sizes)
        return EntranceLimits(sizes, book: book, now: { [clock] in clock.now }, log: { [clock] in clock.lines.append($0) })
    }

    private func request(_ account: String, _ path: String = "/cas/v1/guids", _ method: String = "GET", token: String = "t") -> HTTPRequest {
        HTTPRequest(method: method, path: path,
                    principal: HTTPPrincipal(id: token, name: token, rights: [.casRead], account: account))
    }

    func testAStrangersAddressHasItsShareOfAMinute() {
        let limits = limits { $0.strangers = 3; $0.addresses = 2 }
        XCTAssertEqual((0..<4).map { _ in limits.stranger(from: "192.0.2.7") }, [true, true, true, false])
        // The same sender, written otherwise.
        XCTAssertFalse(limits.stranger(from: "::ffff:192.0.2.7"))
        XCTAssertTrue(limits.stranger(from: "192.0.2.8"))
        // The table is full: whoever else comes is counted together.
        XCTAssertEqual((1...4).map { limits.stranger(from: "198.51.100.\($0)") }, [true, true, true, false])
        XCTAssertTrue(limits.stranger(from: "192.0.2.8"))
        clock.now += 60
        XCTAssertTrue(limits.stranger(from: "192.0.2.7"))
        XCTAssertTrue(limits.stranger(from: "198.51.100.9"))
    }

    /// What is refused before an account is known: no more lines than the
    /// address has requests, whatever it is refused for.
    func testTheLogIsSilentBeyondAnAddresssShare() {
        let limits = limits { $0.strangers = 2 }
        func logged(_ status: HTTPStatus, _ address: String?) -> Bool {
            limits.logsRefusal(of: HTTPRequest(method: "GET", path: "/x", headers: address.map { ["x-forwarded-for": $0] } ?? [:]),
                               HTTPError(status, ""))
        }
        XCTAssertEqual((0..<3).map { _ in logged(.notFound, "192.0.2.7") }, [true, true, false])
        XCTAssertEqual((0..<3).map { _ in logged(.badRequest, nil) }, [true, true, false])
        // The authorizer counts its own; the answer beyond the share is not logged.
        XCTAssertTrue(logged(.unauthorized, "192.0.2.8"))
        XCTAssertFalse(logged(.tooManyRequests, "192.0.2.8"))
        XCTAssertEqual((0..<3).map { _ in limits.stranger(from: "192.0.2.8") }, [true, true, false])
    }

    func testAnAccountsRefusalsAreOneLineAMinute() {
        let limits = limits { $0.held = 0 }
        for _ in 0..<5 { XCTAssertNotNil(limits.enter(request("ada"))) }
        XCTAssertEqual(clock.lines.count, 1, "\(clock.lines)")
        clock.now += 60
        XCTAssertNil(limits.enter(request("ada", "/cas/v1/changes")))
        XCTAssertEqual(clock.lines.count, 2)
        XCTAssertTrue(clock.lines[1].contains("5 requests refused"), clock.lines[1])
    }

    /// A full table is gone through once a second, not for each newcomer.
    func testAFullTableIsClearedOnceASecond() {
        let limits = limits { $0.strangers = 1; $0.addresses = 1 }
        XCTAssertTrue(limits.stranger(from: "192.0.2.1"))
        clock.now += 59.5
        XCTAssertTrue(limits.stranger(from: "192.0.2.2"))   // gone through, nothing over: the others' share
        clock.now += 0.6
        XCTAssertFalse(limits.stranger(from: "192.0.2.3"))  // the first is over, but it is too soon to look
        clock.now += 0.5
        XCTAssertTrue(limits.stranger(from: "192.0.2.3"))
    }

    /// Calls beyond those that may run wait for a turn, in their order; one
    /// that waits too long is told so, and the turn it did not get is not lost.
    func testCallsWaitForTheirTurn() async throws {
        final class Order: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func add(_ line: String) { lock.withLock { lines.append(line) } }
            var all: [String] { lock.withLock { lines } }
        }
        let limits = limits { $0.working = 1; $0.turn = 1 }, order = Order()
        let ada = request("ada")
        func call(_ name: String, for seconds: Double) -> Task<Int, Never> {
            Task {
                await limits.serve(ada) {
                    order.add(name)
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                    return .bytes(Data())
                }.status.code
            }
        }
        var calls: [Task<Int, Never>] = []
        for (name, time) in [("a", 0.4), ("b", 1.5), ("c", 0.0)] {
            calls.append(call(name, for: time))
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Another account's turns, and the long waits, are not held up.
        let bob = await limits.serve(request("bob")) { .bytes(Data()) }
        let wait = await limits.serve(request("ada", "/cas/v1/changes")) { .bytes(Data()) }
        XCTAssertEqual([bob.status.code, wait.status.code], [200, 200])
        XCTAssertEqual(order.all, ["a"])
        var codes: [Int] = []
        for call in calls { codes.append(await call.value) }
        XCTAssertEqual(codes, [200, 200, 503])
        XCTAssertEqual(order.all, ["a", "b"])
        let later = await call("d", for: 0).value
        XCTAssertEqual(later, 200)
    }

    /// An answer counts until it has gone, not until it is made; the next call
    /// waits for the room, and another account has its own.
    func testAnAnswerHoldsItsRoomUntilItHasGone() async throws {
        let limits = limits { $0.accountMemory = 20 << 20; $0.memory = 40 << 20; $0.turn = 0.5 }
        let parts = "/cas/v1/objects/parts", large = Data(count: 10 << 20)
        func call(_ account: String, _ path: String) async -> Int {
            await limits.serve(request(account, path)) { .bytes(large) }.status.code
        }
        let first = await call("ada", parts)
        XCTAssertEqual(first, 200)
        // 10 MB still on their way, 16 more do not fit into 20.
        let second = await call("ada", parts)
        XCTAssertEqual(second, 503)
        let small = await limits.serve(request("ada", "/cas/v1/hello")) { .bytes(Data()) }.status.code
        XCTAssertEqual(small, 200)
        let bob = await call("bob", parts)
        XCTAssertEqual(bob, 200)
        // One that waits starts as soon as the first answer has gone.
        async let waited = call("ada", parts)
        try await Task.sleep(nanoseconds: 100_000_000)
        limits.leave(request("ada", parts), sent: large.count)
        let third = await waited
        XCTAssertEqual(third, 200)
        // Ada's 10 and Bob's 10 of the 40 are held: Eve has room, Dan has not.
        let eve = await call("eve", parts), dan = await call("dan", parts)
        XCTAssertEqual([eve, dan], [200, 503])
    }

    /// An answer as large as the room kept for it lets nobody in when it is
    /// made, only when it has gone.
    func testAFullAnswerLetsNobodyInBeforeItHasGone() async throws {
        let limits = limits { $0.accountMemory = 16 << 20; $0.turn = 5 }
        let parts = "/cas/v1/objects/parts", full = Data(count: 16 << 20)
        final class Started: @unchecked Sendable { var value = false }
        let started = Started()
        let first = Task { await limits.serve(request("ada", parts)) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .bytes(full)
        } }
        try await Task.sleep(nanoseconds: 100_000_000)
        let second = Task { await limits.serve(request("ada", parts)) { started.value = true; return .bytes(Data()) } }
        _ = await first.value
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(started.value)
        limits.leave(request("ada", parts), sent: full.count)
        let code = await second.value.status.code
        XCTAssertEqual(code, 200)
    }

    func testTwoIndexesAreMadeAtOnce() async throws {
        let limits = limits { $0.turn = 0.3 }
        let index = "/cas/v1/objects/x/index"
        func make(_ account: String, for seconds: Double) -> Task<Int, Never> {
            Task { await limits.serve(request(account, index)) {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                return .bytes(Data())
            }.status.code }
        }
        let making = [make("a", for: 0.8), make("b", for: 0.8)]
        try await Task.sleep(nanoseconds: 100_000_000)
        let third = await make("c", for: 0).value
        XCTAssertEqual(third, 503)
        for call in making { let code = await call.value; XCTAssertEqual(code, 200) }
        let later = await make("c", for: 0).value
        XCTAssertEqual(later, 200)
    }

    /// The site's calls: a number of their own, and the same room as the others.
    func testTheSitesCallsAreHeldToo() async throws {
        let limits = limits { $0.accountMemory = 2 << 20; $0.turn = 0.3; $0.siteBytes = 1000 }
        let list = request("ada", "/site/v1/issues", token: EntranceBook.site)
        XCTAssertEqual((0..<5).map { _ in limits.enter(list)?.status.code }, [nil, nil, nil, nil, 429])
        XCTAssertNil(limits.enter(request("ada")), "the app's calls are counted apart")
        limits.leave(list, sent: 0)
        XCTAssertNil(limits.enter(list))
        // Two answers on their way fill the account's room: a third waits in vain.
        var codes: [Int] = []
        for sent in [false, false, true] {
            let answer = await limits.serve(list) { .bytes(Data(count: 1 << 20)) }
            codes.append(answer.status.code)
            if sent { limits.leave(list, sent: answer.body.count) }
        }
        XCTAssertEqual(codes, [200, 200, 503])
        limits.leave(list, sent: 1 << 20)
        let later = await limits.serve(list) { .bytes(Data()) }.status.code
        XCTAssertEqual(later, 200)
        // The day's share of the site is read: the usage and every change stay.
        limits.leave(list, sent: 0)
        XCTAssertEqual(limits.enter(list)?.status.code, 429)
        for (path, method) in [("usage", "GET"), ("me", "GET"), ("password", "POST"), ("tokens/x/revoke", "POST")] {
            let call = request("ada", "/site/v1/\(path)", method, token: EntranceBook.site)
            XCTAssertNil(limits.enter(call), path)
            limits.leave(call, sent: 0)
        }
    }

    /// Who names no account comes in at the site alone.
    func testNobodyComesInAtTheApi() {
        let limits = limits()
        XCTAssertEqual(limits.enter(HTTPRequest(method: "GET", path: "/cas/v1/guids"))?.status.code, 401)
        XCTAssertNil(limits.enter(HTTPRequest(method: "POST", path: "/site/v1/sign-in")))
    }

    func testOneSender() {
        XCTAssertEqual(EntranceLimits.sender("2001:db8:1:2:3::4"), EntranceLimits.sender("2001:db8:1:2:ffff::1"))
        XCTAssertNotEqual(EntranceLimits.sender("2001:db8:1:2::1"), EntranceLimits.sender("2001:db8:1:3::1"))
        XCTAssertEqual(EntranceLimits.sender("::ffff:192.0.2.7"), "192.0.2.7")
    }

    func testAnAccountsLimitsAreItsOwnWhateverItsTokens() {
        let limits = limits { $0.held = 2; $0.waits = 1 }
        XCTAssertNil(limits.enter(request("ada", token: "a")))
        XCTAssertNil(limits.enter(request("ada", token: "b")))
        let third = limits.enter(request("ada", token: "c"))
        XCTAssertEqual(third?.status.code, 429)
        XCTAssertEqual(third?.retryAfter, 5)
        XCTAssertNil(limits.enter(request("bob")))
        // An open app's long waits are counted apart from its calls.
        XCTAssertNil(limits.enter(request("ada", "/cas/v1/changes")))
        XCTAssertNil(limits.enter(request("ada", "/cas/v1/heartbeat")))
        // A call that only ends in the same word is none of them.
        XCTAssertEqual(limits.enter(request("ada", "/cas/v1/library/history/changes"))?.retryAfter, 5)
        XCTAssertEqual(limits.enter(request("ada", "/cas/v1/changes"))?.status.code, 429)
        limits.leave(request("ada", token: "a"), sent: 10)
        XCTAssertNil(limits.enter(request("ada", token: "c")))
    }

    func testTheMinuteTheDayAndTheReports() throws {
        try book.set([.requests: 60, .bytes: 10 << 20, .reports: 2], for: nil)
        let limits = limits()
        func call(_ path: String = "/cas/v1/guids", _ method: String = "GET", sent: Int = 0) -> Int {
            let asked = request("ada", path, method)
            if let refusal = limits.enter(asked) { return refusal.status.code }
            limits.leave(asked, sent: sent)
            return 200
        }
        XCTAssertEqual((0..<61).map { _ in call() }.filter { $0 == 200 }.count, 60)
        XCTAssertEqual(call(), 429)
        clock.now += 60
        XCTAssertEqual((0..<3).map { _ in call("/ghidra/v1/issues", "POST") }, [200, 200, 429])
        XCTAssertEqual(call("/ghidra/v1/issues/mine"), 200)
        clock.now += 60
        XCTAssertEqual([call(sent: 6 << 20), call(sent: 6 << 20), call()], [200, 200, 429])
        XCTAssertNil(limits.enter(request("bob")))
        clock.now += 86_400
        XCTAssertEqual([call(), call("/ghidra/v1/issues", "POST")], [200, 200])
    }

    /// Kept over a restart: a day goes on where it was, and so do the limits.
    func testTheDayAndTheLimitsOutliveTheServer() throws {
        try book.set([.bytes: 20 << 20], for: nil)
        try book.set([.bytes: 10 << 20, .reports: 3], for: "ada")
        let asked = request("ada"), first = limits { $0.held = 2 }
        for _ in 0..<2 { XCTAssertNil(first.enter(asked)) }
        XCTAssertNotNil(first.enter(request("ada", token: "mac")))
        for _ in 0..<2 { first.leave(asked, sent: 5 << 20) }
        try book.flush()

        book = opened()
        let day = try XCTUnwrap(book.today(of: "ada"))
        XCTAssertEqual([day.used.requests, day.used.bytes, day.together, day.used.refused["held"] ?? 0], [3, 10 << 20, 2, 1])
        // Each token its own, the limit over all of them.
        XCTAssertEqual(day.tokens["t"].map { [$0.requests, $0.bytes, $0.refused.count] }, [2, 10 << 20, 0])
        XCTAssertEqual(day.tokens["mac"].map { [$0.requests, $0.bytes, $0.refused["held"] ?? 0] }, [1, 0, 1])
        XCTAssertEqual(limits().enter(request("ada", token: "mac"))?.status.code, 429)
        XCTAssertNil(limits().enter(request("bob")))
        // Corrected, and in force at once; taken away, everybody's counts.
        try book.set([.bytes: 11 << 20], for: "ada")
        XCTAssertNil(limits().enter(asked))
        try book.set([.bytes: nil], for: "ada")
        XCTAssertEqual([book.limit(.bytes, of: "ada"), book.limit(.reports, of: "ada"), book.limit(.bytes, of: "bob")],
                       [20 << 20, 3, 20 << 20])
        // The next day begins anew; the old one is kept its 30 days.
        clock.now += 86_400
        XCTAssertNil(book.today(of: "ada"))
        XCTAssertEqual(book.days(of: "ada").count, 1)
        clock.now += 29 * 86_400
        try book.flush()
        XCTAssertEqual(opened().days(of: "ada").count, 1)
        clock.now += 86_400
        try book.flush()
        XCTAssertEqual(opened().days(of: "ada"), [])
    }

    /// Never no limit: a value out of bounds is refused with all that came with
    /// it, and one that does not read leaves the standard.
    func testAValueThatIsNoneLeavesALimit() throws {
        for wrong in [0, -1, Int.max] {
            XCTAssertThrowsError(try book.set([.requests: 100, .bytes: wrong], for: "ada"))
        }
        XCTAssertEqual(book.limit(.requests, of: "ada"), 1200)
        let shelf = "INSERT INTO record (book, id, body) VALUES ('entrance_limit', ?, ?)"
        try database.run(shelf, [.text("ada"), .text(#"{"account":"ada","limits":{"bytes":0,"requests":90,"nothing":1}}"#)])
        XCTAssertEqual([opened().limit(.bytes, of: "ada"), opened().limit(.requests, of: "ada")], [500 << 20, 90])
        try database.run(shelf, [.text("bob"), .text("{")])
        clock.lines = []
        XCTAssertEqual([opened().limit(.bytes, of: "bob"), opened().limit(.requests, of: "ada")], [500 << 20, 1200])
        XCTAssertFalse(clock.lines.isEmpty)
    }

    func testAllAccountsTogether() {
        let limits = limits { $0.together = 3 }
        for name in ["a", "b", "c"] { XCTAssertNil(limits.enter(request(name))) }
        XCTAssertNil(limits.enter(request("d", "/cas/v1/changes")))
        let busy = limits.enter(request("d"))
        XCTAssertEqual(busy?.status.code, 503)
        XCTAssertNotNil(busy?.retryAfter)
        limits.leave(request("a"), sent: 0)
        XCTAssertNil(limits.enter(request("d")))
    }
}
