import Foundation
import HTTPService
import ServerAuth
import XCTest
@testable import ByteRipperServer
@testable import ServerSite

/// What the public entrance writes down of those who come (`Design/SERVER_ACCOUNTS.md`
/// §9): addresses in files of their own, and the log without a line for each
/// answer.
final class EntranceLogTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var date = Date(timeIntervalSince1970: 1_798_466_400) // 2026-12-28T14:00:00Z
    }

    private let clock = Clock()
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EntranceLogTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func addresses(_ sizes: EntranceAddresses.Sizes = .init()) -> EntranceAddresses {
        EntranceAddresses(folder: folder, sizes, now: { [clock] in clock.date })
    }

    private func came(_ address: String?, _ status: HTTPStatus, login: String? = nil, path: String = "/cas/v1/hello") -> HTTPActivity {
        HTTPActivity(method: "GET", path: path, status: status,
                     principal: login.map { HTTPPrincipal(id: "t", name: "\($0)/mac", rights: [], account: "a", login: $0) }, peer: address)
    }

    private func text(_ day: String) -> String { (try? String(contentsOf: folder.appendingPathComponent("\(day).log"), encoding: .utf8)) ?? "" }

    private func mode(_ url: URL) throws -> Int? { (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue }

    func testAMinuteIsALineForEachAddressAndAccount() throws {
        let log = addresses()
        for status in [HTTPStatus.ok, .ok, .notFound, .internalError] { log.count(came("192.0.2.7", status, login: "ada")) }
        log.count(came("192.0.2.7", .unauthorized, path: "//site/v1/sign-in"))
        log.count(came("192.0.2.7", .ok, path: "/site/v1/sign-in"))
        log.count(came("192.0.2.7", .tooManyRequests, path: "/site/v1/sign-in"))
        log.count(HTTPActivity(method: "GET", path: "/", phase: .started, principal: nil, peer: "198.51.100.1"))
        try log.flush()
        try log.flush()
        XCTAssertEqual(text("2026-12-28"), """
            2026-12-28T14:00:00Z 192.0.2.7 - answered=1 refused=2 failed=0 sign-ins=1 wrong=1
            2026-12-28T14:00:00Z 192.0.2.7 ada answered=2 refused=1 failed=1

            """)
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(folder.appendingPathComponent("2026-12-28.log")), 0o600)
    }

    func testADaysFileIsKeptFourteenDays() throws {
        let log = addresses()
        for _ in 0..<16 {
            log.count(came("192.0.2.7", .ok))
            try log.flush()
            try log.prune()
            clock.date += 86400
        }
        try Data().write(to: folder.appendingPathComponent("2020-01-01.log.txt"))
        // Nobody came: what is too old goes all the same.
        try EntranceAddresses(folder: folder, now: { [clock] in clock.date }).prune()
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(left.first, "2020-01-01.log.txt")
        XCTAssertEqual([left.dropFirst().first, left.last], ["2026-12-31.log", "2027-01-12.log"])
        XCTAssertEqual(left.count, 14)
    }

    func testManyAddressesFillNothing() throws {
        var sizes = EntranceAddresses.Sizes()
        (sizes.rows, sizes.file) = (2, 400)
        let log = addresses(sizes)
        for round in 0..<20 {
            for at in 1...9 { log.count(came("192.0.2.\(at)", .ok)) }
            try log.flush()
            if round == 0 { XCTAssertTrue(text("2026-12-28").contains(" others - answered=7 "), text("2026-12-28")) }
        }
        let after = text("2026-12-28").components(separatedBy: "the file is full")[1]
        XCTAssertFalse(after.contains("192.0.2"), after)
        XCTAssertTrue(after.hasSuffix(" 3 addresses and accounts, answered=9 refused=0 failed=0\n"), after)
        XCTAssertEqual(text("2026-12-28").components(separatedBy: "the file is full").count, 2)
        clock.date += 86400
        log.count(came("192.0.2.1", .ok))
        try log.flush()
        XCTAssertTrue(text("2026-12-29").contains("192.0.2.1"))
    }

    func testSignInsAreALineAMinute() {
        var time: TimeInterval = 0
        let lines = SignInLines(now: { time })
        XCTAssertEqual((0..<5).flatMap { _ in lines.count("sign-ins refused", "a sign-in refused, 401") }, ["a sign-in refused, 401"])
        XCTAssertEqual(lines.count("signed in", "ada signed in"), ["ada signed in"])
        time = 61
        XCTAssertEqual(lines.count("sign-ins refused", "a sign-in refused, 429"), ["sign-ins refused in the minute from 1970-01-01T00:00:00Z: 5", "a sign-in refused, 429"])
        XCTAssertEqual(lines.count("signed in", "bob signed in"), ["bob signed in"])
    }

    func testAnAnswerHasNoLineAndAFaultHas() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let limits = EntranceLimits(book: EntranceBook(database: try ServerSchema.open(in: folder)))
        func logged(_ status: HTTPStatus, _ path: String = "/cas/v1/hello") -> Bool {
            limits.logsAnswer(of: HTTPRequest(method: "GET", path: path), status)
        }
        XCTAssertEqual([HTTPStatus.ok, .notFound, .conflict, .unavailable].map { logged($0) }, [false, false, false, false])
        XCTAssertEqual([HTTPStatus.forbidden, .unauthorized, .internalError].map { logged($0) }, [true, true, true])
        XCTAssertFalse(logged(.unauthorized, "/site/v1/me"))
        XCTAssertTrue(logged(.internalError, "/site/v1/me"))
    }

    #if os(Linux)
    /// Closed, a call that runs loses its connection, nobody is let in, and a
    /// server started again stays closed until it is opened.
    func testTheSwitchHoldsOverARestart() async throws {
        folder = URL(fileURLWithPath: "/tmp/switch-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try ServerSchema.open(in: folder), path = folder.appendingPathComponent("p.sock")
        let entered = expectation(description: "the slow call runs")
        var router = HTTPRouter()
        router.add("GET", "/", access: .open) { _ in HTTPResponse(.ok) }
        router.add("GET", "/slow", access: .open) { _ in
            entered.fulfill()
            try await Task.sleep(for: .seconds(20))
            return HTTPResponse(.ok)
        }
        final class Told: @unchecked Sendable { let lock = NSLock(); var all: [String] = [] }
        let told = Told()
        func made() -> EntranceSwitch {
            var configuration = HTTPServer.Configuration(token: "t")
            configuration.socket = path.path
            return EntranceSwitch(server: HTTPServer(configuration: configuration, router: router), database: database, log: { _ in },
                                  changed: { open, by in told.lock.withLock { told.all.append("\(open) \(by)") } })
        }
        @Sendable func ask(_ what: String) async -> String {
            await PublicEntranceTests.talk(path.path, "GET \(what) HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        }
        let first = made()
        try await first.begin()
        let unopened = await ask("/"), nothing = try await first.set(open: false, by: "max")
        XCTAssertTrue(unopened.hasPrefix("not connected"), "a socket in the configuration lets nobody in: \(unopened)")
        XCTAssertFalse(nothing)
        _ = try await first.set(open: true, by: "max")
        let before = await ask("/")
        XCTAssertTrue(before.contains(" 200 "), before)
        async let slow = ask("/slow")
        await fulfillment(of: [entered], timeout: 5)
        let start = Date()
        let closed = try await first.set(open: false, by: "max"), again = try await first.set(open: false, by: "ada")
        XCTAssertEqual([closed, again], [true, false])
        let cut = await slow
        XCTAssertEqual(cut, "")
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        let shut = await ask("/")
        XCTAssertTrue(shut.hasPrefix("not connected"), shut)
        await first.end()

        let second = made()
        try await second.begin()
        let state = await second.state, still = await ask("/")
        XCTAssertEqual([state.isOpen ? "open" : "closed", state.by], ["closed", "max"])
        XCTAssertTrue(still.hasPrefix("not connected"), still)
        let opened = try await second.set(open: true, by: "ada"), after = await ask("/")
        XCTAssertTrue(opened && after.contains(" 200 "), after)
        // The database takes nothing: closed all the same, and told of.
        try database.run("ALTER TABLE record RENAME TO away")
        do { _ = try await second.set(open: false, by: "eve"); XCTFail("written down") } catch {}
        let dark = await second.state
        XCTAssertEqual([dark.isOpen ? "open" : "closed", dark.by], ["closed", "eve"])
        do { _ = try await second.set(open: true, by: "eve"); XCTFail("written down") } catch {}
        let kept = await ask("/")
        XCTAssertTrue(kept.hasPrefix("not connected"), kept)
        try database.run("ALTER TABLE away RENAME TO record")
        let wrote = try await second.set(open: false, by: "eve")
        XCTAssertTrue(wrote)
        XCTAssertEqual(told.lock.withLock { told.all }, ["true max", "false max", "true ada", "false eve", "false eve"])
        await second.end()
        let ended = await ask("/")
        XCTAssertTrue(ended.hasPrefix("not connected"), ended)

        let third = made()
        try database.run("UPDATE record SET body = '{' WHERE book = 'entrance_switch'")
        try await third.begin()
        let unread = await third.state.isOpen
        XCTAssertFalse(unread)
    }

    /// The whole way: the proxy's address is in the file and in no line of the log.
    func testOverTheSocket() async throws {
        folder = URL(fileURLWithPath: "/tmp/log-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        final class Lines: @unchecked Sendable { let lock = NSLock(); var all: [String] = [] }
        let lines = Lines(), database = try ServerSchema.open(in: folder), log = addresses()
        var router = HTTPRouter()
        router.add("GET", "/", access: .open) { _ in HTTPResponse(.ok) }
        router.add("GET", "/profile", access: .open) { _ in throw HTTPError(.internalError, "broken") }
        let server = PublicEntrance.server(socket: folder.appendingPathComponent("p.sock"), router: router, tokens: TokenStore(database: database),
                                           book: EntranceBook(database: database), addresses: log,
                                           log: { line in lines.lock.withLock { lines.all.append(line) } })
        try await server.start()
        for path in ["/", "/profile"] {
            _ = await PublicEntranceTests.talk(folder.appendingPathComponent("p.sock").path,
                                               "GET \(path) HTTP/1.1\r\nHost: x\r\nConnection: close\r\nX-Forwarded-For: 192.0.2.7\r\n\r\n")
        }
        server.stop()
        try log.flush()
        XCTAssertTrue(text("2026-12-28").contains("192.0.2.7 - answered=1 refused=0 failed=1"), text("2026-12-28"))
        let said = lines.lock.withLock { lines.all }
        XCTAssertEqual(said.filter { $0.contains("GET ") }.count, 1, "\(said)")
        XCTAssertFalse(said.joined().contains("192.0.2"), "\(said)")
    }
    #endif
}
