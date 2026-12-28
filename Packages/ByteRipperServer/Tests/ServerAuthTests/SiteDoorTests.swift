import Foundation
import HTTPService
import ServerDatabase
import XCTest
@testable import ServerAuth

/// Signing in at the public entrance's site (`Design/SERVER_ACCOUNTS.md` §9).
final class SiteDoorTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var time: TimeInterval = 1000
        var date: Date { Date(timeIntervalSince1970: 1_700_000_000 + time) }
    }

    private var scratch: ScratchDirectory!
    private var database: Database!
    private var accounts: AccountStore!
    private var ada: AccountStore.Account!
    private let clock = Clock()
    private let right = "correct horse", new = "battery staple"

    override func setUpWithError() throws {
        scratch = try ScratchDirectory("SiteDoorTests")
        database = try ServerSchema.open(in: scratch.url)
        accounts = try AccountStore(database: database, rounds: 10, now: { [clock] in clock.date })
        ada = try accounts.add(login: "ada", name: "Ada", role: .user, level: .read, temporaryPassword: right)
    }

    override func tearDown() { scratch.cleanedUp() }

    private func door(_ change: (inout SiteLimits) -> Void = { _ in }) -> SiteDoor {
        var limits = SiteLimits()
        change(&limits)
        return SiteDoor(database: database, accounts: accounts, limits: limits, now: { [clock] in clock.time })
    }

    private func status(_ body: () async throws -> some Any) async -> Int {
        do { _ = try await body(); return 200 } catch { return (error as? HTTPError)?.status.code ?? -1 }
    }

    private func attempt(_ door: SiteDoor, _ login: String = "ada", _ password: String = "wrong password",
                         from address: String = "192.0.2.1", _ browser: String? = nil) async -> Int {
        await status { try await door.signIn(login: login, password: password, address: address, browser: browser) }
    }

    /// The two entrances share the table and nothing else.
    func testASessionIsOfOneEntrance() async throws {
        let site = door(), console = ConsoleSessions(database: database)
        let id = try await site.signIn(login: " ADA ", password: right, address: "a", browser: nil).session
        XCTAssertEqual(try site.sessions.account(id)?.login, "ada")
        for text in [id, "site:" + id, "site:" + TokenStore.hash(id), TokenStore.hash(id)] {
            XCTAssertNil(try console.session(text), text)
        }
        let inside = try console.start(ada.id).id
        for text in [inside, "site:" + inside, TokenStore.hash(inside)] { XCTAssertNil(try site.sessions.account(text)) }
        XCTAssertEqual(try console.count(), 1)
        try site.sessions.end(inside)
        XCTAssertNotNil(try console.session(inside))
        try site.sessions.endAll(of: ada.id)
        XCTAssertNil(try console.session(inside))
        XCTAssertNil(try site.sessions.account(id))
    }

    func testASessionEnds() throws {
        let sessions = SiteSessions(database: database), day: TimeInterval = 24 * 3600, start = Date()
        let id = try sessions.start(ada.id, now: start)
        for days in stride(from: 13.0, to: 90, by: 13) { XCTAssertNotNil(try sessions.account(id, now: start + days * day), "\(days)") }
        XCTAssertNil(try sessions.account(id, now: start + 90.1 * day), "used every day, it ends all the same")
        let idle = try sessions.start(ada.id, now: start)
        XCTAssertNil(try sessions.account(idle, now: start + 14.1 * day))
        let other = try sessions.start(ada.id)
        _ = try accounts.update(ada.id, disabled: true)
        XCTAssertNil(try sessions.account(other))
    }

    /// Unknown, wrong, disabled and run out are one answer.
    func testARefusalSaysNothing() async throws {
        let eve = try accounts.add(login: "eve", name: "", role: .user, level: .read, temporaryPassword: right)
        _ = try accounts.update(eve.id, disabled: true)
        var said: Set<String> = []
        let site = door()
        func refused(_ login: String, _ password: String) async {
            do {
                _ = try await site.signIn(login: login, password: password, address: UUID().uuidString, browser: nil)
                XCTFail(login)
            } catch { said.insert("\((error as? HTTPError)?.status.code ?? 0) \((error as? HTTPError)?.message ?? "\(error)")") }
        }
        await refused("nobody", right)
        await refused("ada", "wrong password")
        await refused("eve", right)
        clock.time += 6.9 * 24 * 3600
        _ = try await site.signIn(login: "ada", password: right, address: "x", browser: nil)
        XCTAssertEqual(try accounts.withPasswordsRunOut(), [])
        clock.time += 0.2 * 24 * 3600
        await refused("ada", right)
        XCTAssertEqual(try accounts.withPasswordsRunOut(), [ada.id, eve.id])
        XCTAssertEqual(said.count, 1, "\(said)")
        // The person's own never runs out, and a new temporary one begins anew.
        try accounts.resetPassword(ada.id, to: right)
        try accounts.changePassword(ada.id, from: right, to: new)
        clock.time += 400 * 24 * 3600
        XCTAssertEqual(try accounts.withPasswordsRunOut(), [eve.id])
        XCTAssertNoThrow(try accounts.signIn(login: "ada", password: new))
    }

    /// One given before there were records runs from the first start of this build.
    func testAnEarlierTemporaryPassword() throws {
        try database.run("DELETE FROM record WHERE book = 'temporary_password'")
        clock.time += 30 * 24 * 3600
        let later = try AccountStore(database: database, rounds: 10, now: { [clock] in clock.date })
        XCTAssertNoThrow(try later.signIn(login: "ada", password: right))
        clock.time += 8 * 24 * 3600
        XCTAssertThrowsError(try later.signIn(login: "ada", password: right))
    }

    func testAnAddressHasAShare() async throws {
        let site = door()
        for _ in 0..<5 { let code = await attempt(site); XCTAssertEqual(code, 401) }
        let sixth = await attempt(site, "ada", right)
        XCTAssertEqual(sixth, 429, "the right password too: nobody looked at it")
        let elsewhere = await attempt(site, "ada", right, from: "192.0.2.2")
        XCTAssertEqual(elsewhere, 200)
        clock.time += 61
        // A right one takes nothing of the share.
        for _ in 0..<8 { let code = await attempt(site, "ada", right); XCTAssertEqual(code, 200) }
        for _ in 0..<5 { for _ in 0..<5 { _ = await attempt(site) }; clock.time += 61 }
        let hour = await attempt(site, "ada", right)
        XCTAssertEqual(hour, 429, "30 in the hour")
    }

    /// Attempts at once pass the share no more than one after another.
    func testAttemptsAtOnce() async throws {
        let site = door { $0.waiting = 100 }
        let codes = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<40 { group.addTask { await self.attempt(site) } }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        XCTAssertEqual(codes.filter { $0 == 401 }.count, 5, "\(codes)")
        XCTAssertEqual(codes.filter { $0 == 429 }.count, 35)
    }

    /// Strangers from everywhere close the login to strangers, and not to a
    /// browser its owner has signed in from. A login nobody has does the same.
    func testNobodyKeepsTheOwnerOut() async throws {
        let site = door { $0.loginHour = 6 }
        let own = try await site.signIn(login: "ada", password: right, address: "home", browser: nil).browser
        for login in ["ada", "nobody"] {
            for index in 0..<6 { let code = await attempt(site, login, from: "\(login)\(index)"); XCTAssertEqual(code, 401) }
            let more = await attempt(site, login, right, from: "\(login) more")
            XCTAssertEqual(more, 429, login)
        }
        for browser in [nil, "made up"] {
            let stranger = await attempt(site, "ada", right, from: "new", browser)
            XCTAssertEqual(stranger, 429)
        }
        let owner = await attempt(site, "ada", right, from: "home", own)
        XCTAssertEqual(owner, 200)
        // Known for this account alone, and with a share of its own.
        _ = try accounts.add(login: "bob", name: "", role: .user, level: .read, temporaryPassword: right)
        for index in 0..<6 { _ = await attempt(site, "bob", from: "bob\(index)") }
        let another = await attempt(site, "bob", right, from: "home", own)
        XCTAssertEqual(another, 429)
        var codes: [Int] = []
        for _ in 0..<21 { codes.append(await attempt(site, "ada", from: "home", own)) }
        XCTAssertEqual(codes.filter { $0 == 401 }.count, 20)
        XCTAssertEqual(codes.last, 429)
    }

    func testAFullTable() async throws {
        let site = door { $0.remembered = 3; $0.loginHour = 1000 }
        for index in 0..<8 { let code = await attempt(site, from: "a\(index)"); XCTAssertEqual(code, 401) }
        let ninth = await attempt(site, from: "a9")
        XCTAssertEqual(ninth, 429, "those there is no room for are counted as one")
        clock.time += 3601
        let later = await attempt(site, from: "a10")
        XCTAssertEqual(later, 401)
    }

    /// A full line of strangers leaves a place for a browser that is known.
    func testAPlaceIsKeptForKnownBrowsers() async throws {
        var limits = SiteLimits()
        limits.waiting = 2
        limits.wait = 0.3
        let places = HashPlaces(limits), hold = DispatchSemaphore(value: 0)
        let busy = (0..<3).map { _ in Task { await self.status { try await places.run(known: false) { hold.wait() } } } }
        try await Task.sleep(nanoseconds: 100_000_000)
        let refused = await status { try await places.run(known: false) {} }
        XCTAssertEqual(refused, 503)
        let known = await status { try await places.run(known: true) {} }
        XCTAssertEqual(known, 200)
        try await Task.sleep(nanoseconds: 500_000_000)
        hold.signal()
        var codes: [Int] = []
        for task in busy { codes.append(await task.value) }
        XCTAssertEqual(codes.sorted(), [200, 503, 503], "nobody waits longer than that")
        let after = await status { try await places.run(known: false) {} }
        XCTAssertEqual(after, 200)
    }

    func testAChangeOfThePassword() async throws {
        let site = door(), first = try await site.signIn(login: "ada", password: right, address: "a", browser: nil)
        let inside = try ConsoleSessions(database: database).start(ada.id).id
        for index in 0..<10 {
            let code = await status { try await site.changePassword(of: first.account, from: "wrong password", to: new, address: "c\(index)") }
            XCTAssertEqual(code, 401)
        }
        let stopped = await status { try await site.changePassword(of: first.account, from: right, to: new, address: "z") }
        XCTAssertEqual(stopped, 429)
        let signIn = await attempt(site, "ada", right, from: "b")
        XCTAssertEqual(signIn, 200, "a stolen session does not close the way in")
        clock.time += 3601
        let changed = try await site.changePassword(of: first.account, from: right, to: new, address: "z")
        XCTAssertFalse(changed.account.temporaryPassword)
        XCTAssertNotNil(try site.sessions.account(changed.session))
        XCTAssertNil(try site.sessions.account(first.session))
        XCTAssertNil(try ConsoleSessions(database: database).session(inside))
        let browsers = KnownBrowsers(database: database, most: 10)
        XCTAssertNil(try browsers.known(first.browser, to: ada.id))
        XCTAssertNotNil(try browsers.known(changed.browser, to: ada.id))
    }

    /// The password is changed, reset or the account disabled after the old
    /// password was found right: nothing comes of it, at either entrance.
    func testAChangeWhileAPasswordIsLookedAt() async throws {
        let site = door(), console = ServerAuthorizer(tokens: TokenStore(database: database), accounts: accounts,
                                                      sessions: ConsoleSessions(database: database))
        let other = try AccountStore(database: database, rounds: 10, now: { [clock] in clock.date }), id = ada.id
        let own = "the owner's own", temporary = "given anew 12"
        let meanwhile: [(name: String, act: @Sendable () throws -> Void, then: String)] = [
            ("change", { try other.changePassword(id, from: "correct horse", to: own) }, own),
            ("reset", { try other.resetPassword(id, to: temporary) }, temporary),
            ("disabled", { _ = try other.update(id, disabled: true) }, right),
        ]
        let account = ada!, right = right, new = new
        let late: [(name: String, act: () async throws -> Void)] = [
            ("site sign-in", { _ = try await site.signIn(login: "ada", password: right, address: UUID().uuidString, browser: nil) }),
            ("site change", { _ = try await site.changePassword(of: account, from: right, to: new, address: UUID().uuidString) }),
            ("console sign-in", { _ = try console.signIn(login: "ada", password: right) }),
            ("console change", { _ = try console.changePassword(of: id, from: right, to: new) }),
        ]
        for change in meanwhile {
            for call in late {
                _ = try accounts.update(id, disabled: false)
                try accounts.resetPassword(id, to: right)
                accounts.checked.act = { do { try change.act() } catch { XCTFail("\(change.name): \(error)") } }
                do {
                    try await call.act()
                    XCTFail("\(call.name) after \(change.name)")
                } catch {
                    XCTAssertTrue((error as? HTTPError)?.status.code == 401 || error as? AccountStore.Failure == .wrongPassword,
                                  "\(call.name), \(change.name): \(error)")
                }
                accounts.checked.act = nil
                for table in ["session WHERE account = ?", "record WHERE book = 'known_browser' AND id LIKE ? || '/%'"] {
                    XCTAssertEqual(try database.rows("SELECT count(*) AS n FROM \(table)", [.text(id)]).first?.int("n"), 0,
                                   "\(call.name), \(change.name)")
                }
                _ = try accounts.update(id, disabled: false)
                XCTAssertNoThrow(try accounts.signIn(login: "ada", password: change.then), "\(call.name), \(change.name)")
            }
        }
    }

    /// The right password has a bound too, which a wrong one does not use up.
    func testRightPasswordsHaveABound() async throws {
        let site = door { $0.rightHour = 4; $0.sessions = 3 }
        for _ in 0..<3 { _ = await attempt(site) }
        var sessions: [String] = []
        for _ in 0..<4 { sessions.append(try await site.signIn(login: "ada", password: right, address: "a", browser: nil).session) }
        XCTAssertEqual(try sessions.map { try site.sessions.account($0) != nil }, [false, true, true, true], "the oldest goes")
        let fifth = await attempt(site, "ada", right, from: "a")
        XCTAssertEqual(fifth, 429)
        let change = await status { try await site.changePassword(of: self.ada, from: self.right, to: self.new, address: "a") }
        XCTAssertEqual(change, 429)
        XCTAssertNoThrow(try accounts.signIn(login: "ada", password: right), "a refused change changed nothing")
        XCTAssertNotNil(try site.sessions.account(sessions[3]))
        let inside = ConsoleSessions(database: database)
        for _ in 0..<5 { _ = try inside.start(ada.id) }
        XCTAssertEqual(try inside.count(), 5)
        clock.time += 3601
        let later = await attempt(site, "ada", right, from: "a")
        XCTAssertEqual(later, 200)
    }

    func testAnAccountsBrowsersAreFew() throws {
        let browsers = KnownBrowsers(database: database, most: 3)
        let given = try (0..<5).map { _ in try browsers.remember(ada.id, presented: nil) }
        XCTAssertEqual(try given.map { try browsers.known($0, to: ada.id) != nil }, [false, false, true, true, true])
        XCTAssertEqual(try browsers.remember(ada.id, presented: given[2]), given[2])
        _ = try browsers.remember(ada.id, presented: nil)
        XCTAssertEqual(try given.map { try browsers.known($0, to: ada.id) != nil }, [false, false, true, false, true],
                       "used again, it is the newest")
    }

    func testATokensName() throws {
        let tokens = TokenStore(database: database)
        for name in [String(repeating: "a", count: 41), "a\nb", "a\u{202E}b", "a\u{200B}b", "a\u{2028}b"] {
            XCTAssertThrowsError(try tokens.add(name: name, rights: [], account: ada)) {
                XCTAssertEqual($0 as? TokenStore.Failure, .badName)
            }
        }
        for name in [String(repeating: "a", count: 40), "Ноутбук в мастерской", "Bench PC (left)"] {
            XCTAssertNoThrow(try tokens.add(name: name, rights: [], account: ada))
        }
    }
}
