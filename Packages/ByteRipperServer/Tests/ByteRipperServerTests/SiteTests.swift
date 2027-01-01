import CASService
import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerDatabase
import XCTest
@testable import ByteRipperServer
@testable import ServerAuth
@testable import ServerSite

/// The site at the public entrance (`Design/SERVER_ACCOUNTS.md` §9): a request
/// goes through what the listener asks of it, the screen, the authorizer and
/// the limits, and then to its route. No Ghidra is started.
final class SiteTests: XCTestCase {
    private var directory: URL!
    private var authorizer: ServerAuthorizer!
    private var host: GhidraHost!
    private var book: EntranceBook!
    private var site: Site!
    private var router: HTTPRouter!
    private var limits: EntranceLimits!
    private var cas: CASService!
    private var all: HTTPRouter!

    private let origin = "https://site.example", password = "correct horse"

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: "/tmp/site-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try ServerSchema.open(in: directory)
        authorizer = ServerAuthorizer(tokens: TokenStore(database: database), accounts: try AccountStore(database: database, rounds: 10),
                                      sessions: ConsoleSessions(database: database))
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        cas = try CASService(store: store)
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("GhidraProjects"),
                                                   ghidraHome: directory.appendingPathComponent("none"), holder: "local",
                                                   books: try ReviewBooks(database: database)),
                              writer: store)
        all = cas.routes()
        all.merge(GhidraRoutes.routes(host: host, published: {}))
        book = EntranceBook(database: database)
        try begin()
    }

    override func tearDown() {
        (site, limits, router, authorizer, book, host, cas, all) = (nil, nil, nil, nil, nil, nil, nil, nil)
        try? FileManager.default.removeItem(at: directory)
    }

    /// The entrance, with shares nobody has used yet.
    private func begin() throws {
        site = try PublicEntrance.site(origin: origin, authorizer: authorizer, book: book, ghidra: host, log: { _ in })
        limits = EntranceLimits(book: book)
        router = try PublicEntrance.router(cas: cas, all: all, ghidra: host, tokens: authorizer.tokens, book: book, site: site)
    }

    private struct Answer {
        let code: Int
        let response: HTTPResponse
        var text: String { String(decoding: response.body, as: UTF8.self) }
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:] }
        /// The cookies a browser sends back.
        var cookies: String { response.cookies.map { String($0.prefix { $0 != ";" }) }.joined(separator: "; ") }
    }

    private func call(_ method: String, _ path: String, _ body: [String: String] = [:], cookie: String = "", from: String = "192.0.2.7",
                      headers more: [String: String?] = [:]) async -> Answer {
        var headers = ["x-forwarded-for": from, "origin": origin, "content-type": "application/json", "cookie": cookie]
        for (name, value) in more { headers[name] = value }
        var request = HTTPRequest(method: method, path: path, query: [:], headers: headers,
                                  body: method == "GET" ? Data() : try! JSONEncoder().encode(body))
        func refused(_ error: HTTPError) -> Answer { Answer(code: error.status.code, response: .error(error)) }
        if let refusal = site.screen(request) { return refused(refusal) }
        guard let route = router.route(method: method, path: path) else { return Answer(code: 404, response: HTTPResponse(.notFound)) }
        if route.access != .open {
            do {
                request.principal = try PublicAuthorizer(tokens: authorizer.tokens, limits: limits, site: site, log: { _ in }).principal(for: request)
            } catch { return refused(error as! HTTPError) }
        }
        if let refusal = limits.enter(request) { return refused(refusal) }
        let router = router!, asked = request
        let response = await limits.serve(request) { await router.handle(asked) }
        limits.leave(request, sent: response.body.count)
        return Answer(code: response.status.code, response: response)
    }

    @discardableResult
    private func account(_ login: String, _ level: AccessLevel = .read, role: Role = .user, temporary: Bool = false) throws -> AccountStore.Account {
        let made = try authorizer.accounts.add(login: login, name: "", role: role, level: level, temporaryPassword: temporary ? password : "given at first")
        if !temporary { try authorizer.accounts.changePassword(made.id, from: "given at first", to: password) }
        return try XCTUnwrap(authorizer.accounts.account(made.id))
    }

    private func enter(_ login: String) async -> String {
        let answer = await call("POST", "/site/v1/sign-in", ["login": login, "password": password])
        XCTAssertEqual(answer.code, 200, answer.text)
        return answer.cookies
    }

    private var path: (String) -> String { { $0.replacingOccurrences(of: ":id", with: "none") } }

    func testItIsServedOnlyWithAnOrigin() throws {
        let without = try PublicEntrance.router(cas: cas, all: all, ghidra: host, tokens: authorizer.tokens, book: book)
        for route in Site.routes {
            XCTAssertNil(without.route(method: route.method, path: path(route.pattern)), route.pattern)
            XCTAssertNotNil(router.route(method: route.method, path: path(route.pattern)), route.pattern)
        }
        for route in PublicEntrance.routes {
            XCTAssertNotEqual(router.route(method: route.method, path: path(route.pattern))?.access, .open, route.pattern)
        }
        XCTAssertEqual(Site.calls.filter { router.route(method: $0.method, path: path($0.pattern))?.access == .open }.map(\.pattern), ["/site/v1/sign-in"])
        for wrong in ["http://a.example", "https://a.example/", "https://A.example", "https://a.example:443", "https://", "a.example",
                      "https://a.example\n", "https://a.example https://b.example", "null", "*"] {
            XCTAssertNil(Site.origin(wrong), wrong)
        }
        guard case .serve(let plain) = try ServerCommand.parse(["serve", "--no-config"]),
              case .serve(let named) = try ServerCommand.parse(["serve", "--no-config", "--public-origin", "https://a.example:8443"])
        else { return XCTFail("not a serve") }
        XCTAssertNil(plain.publicOrigin)
        XCTAssertEqual(named.publicOrigin, "https://a.example:8443")
        XCTAssertThrowsError(try ServerCommand.parse(["serve", "--no-config", "--public-origin", "http://a.example"]))
    }

    func testSigningInAndOut() async throws {
        try account("ada")
        let entered = await call("POST", "/site/v1/sign-in", ["login": "Ada", "password": password])
        XCTAssertEqual(entered.code, 200)
        XCTAssertEqual(entered.response.cookies.count, 2)
        for cookie in entered.response.cookies {
            XCTAssertTrue(cookie.hasPrefix("__Host-byteripper-"), cookie)
            for part in ["; Path=/;", "; Secure", "; HttpOnly", "; SameSite=Strict"] { XCTAssertTrue(cookie.contains(part), cookie) }
            XCTAssertFalse(cookie.contains("Domain"))
        }
        XCTAssertEqual(entered.response.headers["cache-control"], "no-store")
        let me = await call("GET", "/site/v1/me", cookie: entered.cookies)
        XCTAssertEqual(me.json["login"] as? String, "ada")
        let renamed = await call("POST", "/site/v1/profile", ["name": "Ada L."], cookie: entered.cookies)
        XCTAssertEqual(renamed.json["name"] as? String, "Ada L.")
        let hidden = await call("POST", "/site/v1/profile", ["name": "a\u{202E}b"], cookie: entered.cookies)
        XCTAssertEqual(hidden.code, 422)

        let second = await enter("ada")
        let out = await call("POST", "/site/v1/sign-out", cookie: second)
        XCTAssertEqual([out.code, out.response.cookies.count], [200, 1])
        XCTAssertTrue(out.response.cookies[0].contains("Max-Age=0"))
        var codes = [await call("GET", "/site/v1/me", cookie: second).code, await call("GET", "/site/v1/me", cookie: entered.cookies).code]
        XCTAssertEqual(codes, [401, 200])
        let inside = try authorizer.signIn(login: "ada", password: password).id
        let third = await enter("ada")
        _ = await call("POST", "/site/v1/sign-out-everywhere", cookie: third)
        codes = [await call("GET", "/site/v1/me", cookie: entered.cookies).code, await call("GET", "/site/v1/me", cookie: third).code,
                 await call("GET", "/site/v1/me", cookie: "__Host-byteripper-site=\(inside)").code]
        XCTAssertEqual(codes, [401, 401, 401])
        XCTAssertEqual(try authorizer.sessions.count(), 0)
    }

    /// No change is without the site's own Origin and a JSON body, signing in
    /// and out too.
    func testAChangeComesFromTheSitesOwnPage() async throws {
        try account("ada")
        let cookie = await enter("ada")
        for route in Site.calls where route.method != "GET" {
            for origin in [nil, "null", "", "http://site.example", "https://site.example:8443", "https://site.example.evil", "https://evil.example",
                           "https://SITE.example"] as [String?] {
                let answer = await call(route.method, path(route.pattern), ["login": "ada", "password": password], cookie: cookie,
                                        headers: ["origin": origin])
                XCTAssertEqual(answer.code, 403, "\(route.pattern) \(origin ?? "none")")
                XCTAssertTrue(answer.response.cookies.isEmpty)
            }
            for type in [nil, "text/plain", "application/x-www-form-urlencoded", "multipart/form-data", "text/plain; application/json"] as [String?] {
                let answer = await call(route.method, path(route.pattern), cookie: cookie, headers: ["content-type": type])
                XCTAssertEqual(answer.code, 400, "\(route.pattern) \(type ?? "none")")
            }
        }
        let still = await call("GET", "/site/v1/me", cookie: cookie, headers: ["origin": nil])
        XCTAssertEqual(still.code, 200)
        let slashes = await call("POST", "//site/v1/sign-out", cookie: cookie, headers: ["origin": "https://evil.example"])
        XCTAssertEqual(slashes.code, 403)
    }

    /// A token is nothing at the site, and a session nothing beside it.
    func testATokenAndASessionAreApart() async throws {
        let ada = try account("ada", .review)
        let bearer = "Bearer " + (try authorizer.tokens.add(name: "mac", rights: [.casRead, .casWrite, .ghidraUse, .agent], account: ada).secret)
        let cookie = await enter("ada")
        for route in Site.calls where route.pattern != "/site/v1/sign-in" {
            let answer = await call(route.method, path(route.pattern), headers: ["authorization": bearer])
            XCTAssertEqual(answer.code, 401, route.pattern)
        }
        for route in PublicEntrance.routes {
            let answer = await call(route.method, path(route.pattern), cookie: cookie)
            XCTAssertEqual(answer.code, 401, route.pattern)
        }
        let known = await call("GET", "/cas/v1/hello", headers: ["authorization": bearer])
        XCTAssertEqual(known.code, 200)
        // Not by the listener's word alone: the route looks too.
        var request = HTTPRequest(method: "GET", path: "/site/v1/me", query: [:], headers: [:], body: Data())
        request.principal = HTTPPrincipal(id: "a token", name: "ada/mac", rights: Set(HTTPRight.allCases), account: ada.id)
        let direct = await router.handle(request)
        XCTAssertEqual(direct.status.code, 401)
    }

    func testATemporaryPasswordOpensItsChangeAlone() async throws {
        try account("ada", temporary: true)
        let entered = await call("POST", "/site/v1/sign-in", ["login": "ada", "password": password])
        XCTAssertEqual(entered.json["must_change_password"] as? Bool, true)
        let open = ["/site/v1/sign-in", "/site/v1/me", "/site/v1/password", "/site/v1/sign-out"]
        for route in Site.calls where !open.contains(route.pattern) {
            let answer = await call(route.method, path(route.pattern), ["name": "x"], cookie: entered.cookies)
            XCTAssertEqual(answer.code, 403, route.pattern)
            XCTAssertEqual(answer.json["code"] as? String, "password_must_change")
        }
        let wrong = await call("POST", "/site/v1/password", ["old": "not the one", "new": "her own words"], cookie: entered.cookies)
        XCTAssertEqual([wrong.json["code"] as? String, "\(wrong.code)"], ["wrong_password", "401"])
        let changed = await call("POST", "/site/v1/password", ["old": password, "new": "her own words"], cookie: entered.cookies)
        XCTAssertEqual(changed.code, 200, changed.text)
        let codes = [await call("GET", "/site/v1/tokens", cookie: entered.cookies).code, await call("GET", "/site/v1/tokens", cookie: changed.cookies).code]
        XCTAssertEqual(codes, [401, 200])
    }

    func testAPersonsTokens() async throws {
        let ada = try account("ada", .review), bob = try account("bob")
        let more = try authorizer.tokens.add(name: "old", rights: [.casRead, .casWrite], account: ada).token
        let bobs = try authorizer.tokens.add(name: "his", rights: [.casRead], account: bob).token
        let cookie = await enter("ada")
        let made = await call("POST", "/site/v1/tokens", ["name": "Laptop"], cookie: cookie)
        XCTAssertEqual(made.json["name"] as? String, "ada/Laptop", made.text)
        let id = try XCTUnwrap(made.json["id"] as? String), secret = try XCTUnwrap(made.json["secret"] as? String)
        XCTAssertEqual(try authorizer.tokens.tokens(of: ada.id).first { $0.id == id }?.granted, [.casRead, .agent])
        XCTAssertNotNil(try authorizer.tokens.principal(for: secret))
        let listed = await call("GET", "/site/v1/tokens", cookie: cookie)
        XCTAssertEqual((listed.json["tokens"] as? [[String: Any]])?.map { $0["renewable"] as? Bool }, [false, true])
        XCTAssertFalse(listed.text.contains(secret))

        let renewed = await call("POST", "/site/v1/tokens/\(id)/rotate", cookie: cookie)
        XCTAssertNil(try authorizer.tokens.principal(for: secret))
        XCTAssertNotNil(try authorizer.tokens.principal(for: XCTUnwrap(renewed.json["secret"] as? String)))
        // Another account's is not there, by its id or its name, and stays.
        for others in [bobs.id, "bob%2Fhis", "his", "none"] {
            for what in ["rotate", "revoke"] {
                let answer = await call("POST", "/site/v1/tokens/\(others)/\(what)", cookie: cookie)
                XCTAssertEqual(answer.code, 404, others)
            }
        }
        XCTAssertEqual(try authorizer.tokens.tokens(of: bob.id).map(\.revoked), [false])
        let beyond = await call("POST", "/site/v1/tokens/\(more.id)/rotate", cookie: cookie)
        XCTAssertEqual(beyond.code, 403)
        for (name, code) in [("Laptop", 409), ("a/b", 422), ("", 422), ("a\nb", 422), ("b", 200), ("c", 200), ("d", 200), ("e", 409)] {
            let answer = await call("POST", "/site/v1/tokens", ["name": name], cookie: cookie)
            XCTAssertEqual(answer.code, code, "\(name): \(answer.text)")
        }
        let gone = await call("POST", "/site/v1/tokens/\(more.id)/revoke", cookie: cookie)
        XCTAssertEqual(gone.code, 200)
        // Twenty made or renewed in a day; what was refused is not counted.
        var codes: [Int] = []
        for _ in 0..<16 { codes.append(await call("POST", "/site/v1/tokens/\(id)/rotate", cookie: cookie).code) }
        XCTAssertEqual(codes, Array(repeating: 200, count: 15) + [429])
        let revoked = await call("POST", "/site/v1/tokens/\(id)/revoke", cookie: cookie)
        XCTAssertEqual(revoked.code, 200)
    }

    /// Every route of the table, as an administrator and as a user: the same
    /// answers, of their own account, and of nobody else's.
    func testAnAdministratorIsAPersonHere() async throws {
        let boss = try account("boss", role: .admin), eve = try account("eve"), ada = try account("olga", .review)
        let hers = try authorizer.tokens.add(name: "secretmac", rights: [.casRead], account: ada).token
        let reports = try XCTUnwrap(host.issues)
        _ = try await reports.report(.init(tool: "olga's tool", expected: "e"), by: Self.holder(hers.name))
        book.count(ada.id, token: hers.id) { $0.requests += 7 }
        var answers: [String: [String]] = [:]
        for person in [boss, eve] {
            _ = try await reports.report(.init(tool: "own tool", expected: "e"),
                                         by: Self.holder(try authorizer.tokens.add(name: "own", rights: [.casRead], account: person).token.name))
            let cookie = await enter(person.login)
            for route in Site.calls where !route.pattern.contains("sign") {
                let body = ["name": "New", "old": "wrong password", "new": "another password"]
                let answer = await call(route.method, route.pattern.replacingOccurrences(of: ":id", with: hers.id), body, cookie: cookie)
                // A login no id can hold: ids are in hex digits.
                for foreign in ["olga", hers.id, ada.id] { XCTAssertFalse(answer.text.contains(foreign), "\(person.login) \(route.pattern): \(answer.text)") }
                answers["\(route.method) \(route.pattern)", default: []].append(
                    "\(answer.code) \(answer.json.keys.sorted()) \((answer.json["rows"] as? [Any])?.count ?? -1) \((answer.json["tokens"] as? [Any])?.count ?? -1)")
            }
        }
        XCTAssertEqual(answers.count, Site.calls.count - 3)
        for (route, both) in answers { XCTAssertEqual(both.first, both.last, route) }
        XCTAssertEqual(answers["GET /site/v1/issues"]?.first, "200 [\"all\", \"closed\", \"rows\"] 1 -1")
        XCTAssertEqual(try authorizer.tokens.tokens(of: ada.id).map(\.revoked), [false])
        // What the site makes for an administrator is a reader's token.
        let made = try authorizer.tokens.tokens(of: boss.id).filter { $0.name == "boss/New" }
        XCTAssertEqual(made.count, 1)
        XCTAssertTrue(made.allSatisfy { $0.granted.isSubset(of: [.casRead, .agent]) })
    }

    /// Many long reports and a long ticket: short lists, one record at a time
    /// with its texts, no answer over 1 MB and no name of anybody.
    func testRecordsAreShown() async throws {
        let ada = try account("ada", .review), bob = try account("bob", .review)
        func holder(_ account: AccountStore.Account) throws -> String {
            Self.holder(try authorizer.tokens.add(name: "mac", rights: [.casRead], account: account).token.name)
        }
        let hers = try holder(ada), his = try holder(bob), long = String(repeating: "\u{1}", count: 16 << 10)
        let issues = try XCTUnwrap(host.issues), tickets = try XCTUnwrap(host.tickets)
        var last = ""
        for _ in 0..<60 { last = try await issues.report(.init(tool: "t", arguments: long, answer: long, expected: long, note: long), by: hers).id }
        let others = try await issues.report(.init(tool: "t", expected: "his words"), by: his).id
        _ = try await issues.setStatus(last, .awaitingConfirmation, by: "root", note: "\(his) saw it in /data/support/server.db")
        let cookie = await enter("ada")
        let list = await call("GET", "/site/v1/issues", cookie: cookie)
        XCTAssertEqual([(list.json["rows"] as? [Any])?.count, list.json["all"] as? Int], [50, 60])
        XCTAssertLessThan(list.response.body.count, 20_000)
        XCTAssertEqual((list.json["closed"] as? [String: Any])?["all"] as? Int, 0)
        // Closed ones stand apart, however many there are: the open ones stay on the list.
        let newer = try await issues.list(of: [hers]).filter { $0.id != last }.prefix(55)
        for (index, each) in newer.enumerated() {
            _ = try await issues.setStatus(each.id, index % 2 == 0 ? .resolved : .noChange, by: "root", note: "done")
        }
        let apart = await call("GET", "/site/v1/issues", cookie: cookie), closed = try XCTUnwrap(apart.json["closed"] as? [String: Any])
        XCTAssertEqual([(apart.json["rows"] as? [Any])?.count, apart.json["all"] as? Int], [5, 5])
        XCTAssertEqual([(closed["rows"] as? [Any])?.count, closed["all"] as? Int], [50, 55])
        XCTAssertTrue((apart.json["rows"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == last }, "a report to confirm is open")
        let one = await call("GET", "/site/v1/issues/\(last)", cookie: cookie)
        XCTAssertEqual((one.json["expected"] as? String)?.count, long.count)
        XCTAssertLessThan(one.response.body.count, 1 << 20)
        let foreign = await call("GET", "/site/v1/issues/\(others)", cookie: cookie)
        XCTAssertEqual(foreign.code, 404)

        let module = String(repeating: "a", count: 64), his2 = String(repeating: "b", count: 64)
        for index in 0..<30 {
            _ = try await tickets.add(.init(severity: .wrong, text: "\(index) " + (index == 29 ? "" : "\(his) /data/support/server.db ") + long), module: module, name: "M", reviewer: nil,
                                      by: .init(author: index == 29 ? "Ada's agent" : "Bob's agent", holder: index == 29 ? hers : his))
        }
        _ = try await tickets.add(.init(severity: .wrong, text: "x"), module: his2, name: nil, reviewer: nil, by: .init(author: "Bob's agent", holder: his))
        let board = await call("GET", "/site/v1/tickets", cookie: cookie)
        XCTAssertEqual((board.json["rows"] as? [Any])?.count, 1)
        let ticket = await call("GET", "/site/v1/tickets/\(module)", cookie: cookie)
        let shown = try XCTUnwrap(ticket.json["shown"] as? [[String: Any]])
        XCTAssertLessThan(ticket.response.body.count, 1 << 20)
        XCTAssertEqual(shown.count + (ticket.json["left_out"] as? Int ?? 0), 30)
        XCTAssertGreaterThan(shown.count, 5)
        XCTAssertEqual(shown.last?["own"] as? Bool, true)
        XCTAssertTrue((shown.last?["text"] as? String)?.hasPrefix("29 ") ?? false)
        for text in [list, one, board, ticket].map(\.text) { XCTAssertFalse(text.contains("agent") || text.contains("bob") || text.contains("token ") || text.contains("/data")) }
        let hidden = await call("GET", "/site/v1/tickets/\(his2)", cookie: cookie)
        XCTAssertEqual(hidden.code, 404)
    }

    private static func holder(_ name: String) -> String { "token \(name)" }

    func testItsLimitsAreItsOwn() async throws {
        let ada = try account("ada")
        let cookie = await enter("ada")
        try book.set([.bytes: EntranceBook.Limit.bytes.bounds.lowerBound], for: ada.id)
        book.count(ada.id, token: "t") { $0.bytes += 1 << 40 }
        var codes: [Int] = []
        for _ in 0..<61 { codes.append(await call("GET", "/site/v1/usage", cookie: cookie).code) }
        XCTAssertEqual(codes, Array(repeating: 200, count: 60) + [429], "over the day's bytes a person still sees it")
        let used = try XCTUnwrap(book.today(of: ada.id)?.tokens[EntranceBook.site])
        XCTAssertEqual([used.requests, used.refused.values.reduce(0, +)], [61, 1])
        XCTAssertGreaterThan(used.bytes, 0)
        // Without a session: sixty from an address, which take nothing from the
        // thirty at the API.
        codes = []
        for _ in 0..<60 { codes.append(await call("GET", "/site/v1/me", from: "192.0.2.9").code) }
        XCTAssertEqual(Set(codes), [401])
        codes = [await call("POST", "/site/v1/sign-in", ["login": "x", "password": "y"], from: "192.0.2.9").code,
                 await call("GET", "/site/v1/me", from: "192.0.2.9").code, await call("GET", "/cas/v1/hello", from: "192.0.2.9").code]
        XCTAssertEqual(codes, [429, 429, 401])
    }

    /// One line at home is one sender, whatever address of it is written.
    func testTheSenderOfASignIn() async throws {
        try account("ada")
        var codes: [Int] = []
        for at in 1...6 {
            codes.append(await call("POST", "/site/v1/sign-in", ["login": "nobody\(at)", "password": "wrong"], from: "2001:db8:0:1::\(at)").code)
        }
        XCTAssertEqual(codes, [401, 401, 401, 401, 401, 429])
        let other = await call("POST", "/site/v1/sign-in", ["login": "ada", "password": password], from: "2001:db8:0:2::1")
        XCTAssertEqual(other.code, 200)
        for sender in ["", "192.0.2.7, 10.0.0.1"] {
            let answer = await call("POST", "/site/v1/sign-in", ["login": "ada", "password": password], from: sender)
            XCTAssertEqual(answer.code, 400)
            XCTAssertTrue(answer.response.cookies.isEmpty)
        }
    }

    /// The pages are open and hold nothing of an account; what they load is
    /// named by its content and is there.
    func testThePages() async throws {
        let page = await call("GET", "/")
        XCTAssertEqual(page.code, 200)
        XCTAssertFalse(page.text.contains("{version}"))
        for path in SitePages.pages {
            let same = await call("GET", path)
            XCTAssertEqual(same.text, page.text, path)
            XCTAssertEqual(same.response.headers["cache-control"], "no-store")
        }
        for asset in SitePages.assets {
            XCTAssertTrue(page.text.contains("\"/assets/\(asset)?v="), asset)
            let file = await call("GET", "/assets/\(asset)")
            XCTAssertEqual(file.code, 200, asset)
            XCTAssertGreaterThan(file.response.body.count, 500)
            for word in ["/admin", "innerHTML", "http://", "https://", " style="] where !asset.hasSuffix("png") {
                XCTAssertFalse(file.text.contains(word), "\(asset): \(word)")
            }
        }
        // One line of the policy lets no script in the page itself run.
        XCTAssertNil(page.text.range(of: "<script(?![^>]*src=)|\\son[a-z]+=|style=", options: .regularExpression))
        for path in ["/assets/", "/assets/index.html", "/assets/../Site.swift", "/tokens/x", "/admin"] {
            let none = await call("GET", path)
            XCTAssertEqual(none.code, 404, path)
        }
        // Opening pages is counted with the other visits of the address.
        var codes: Set<Int> = []
        for _ in 0..<60 { codes.insert(await call("GET", "/", from: "192.0.2.77").code) }
        let more = await call("GET", "/", from: "192.0.2.77")
        XCTAssertEqual([codes, [more.code]], [[200], [429]])
    }

    func testWhatFailsInsideIsNotTold() async throws {
        let ada = try account("ada")
        struct Inside: Error { let path = "/data/store/secret" }
        final class Lines: @unchecked Sendable { var all: [String] = [] }
        let lines = Lines()
        var router = HTTPRouter()
        try Site(door: SiteDoor(database: authorizer.tokens.database, accounts: authorizer.accounts), accounts: authorizer.accounts, tokens: authorizer.tokens,
             records: .init(usage: { _ in throw Inside() }, issues: { _ in throw Inside() }, issue: { _, _ in throw Inside() },
                            tickets: { _ in throw Inside() }, ticket: { _, _ in throw Inside() }),
             origin: origin, sender: { _ in "a" }, log: { lines.all.append($0) }).add(to: &router)
        for path in ["usage", "issues", "tickets"] {
            var request = HTTPRequest(method: "GET", path: "/site/v1/\(path)", query: [:], headers: [:], body: Data())
            request.principal = HTTPPrincipal(id: EntranceBook.site, name: "ada", rights: [], account: ada.id)
            let answer = await router.handle(request)
            XCTAssertEqual(answer.status.code, 500)
            XCTAssertFalse(String(decoding: answer.body, as: UTF8.self).contains("secret"))
        }
        XCTAssertEqual(lines.all.filter { $0.contains("secret") }.count, 3)
    }

    #if os(Linux)
    /// Over the socket, as the proxy speaks: the headers every answer has, a
    /// refusal before any route too.
    func testOverTheSocket() async throws {
        try account("ada")
        let socket = directory.appendingPathComponent("p.sock")
        let server = PublicEntrance.server(socket: socket, router: router, tokens: authorizer.tokens, book: book, site: site, log: { _ in })
        try await server.start()
        defer { server.stop() }
        let body = "{\"login\":\"ada\",\"password\":\"\(password)\"}"
        func post(_ headers: String) -> String {
            "POST /site/v1/sign-in HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\(headers)\r\n\(body)"
        }
        let from = "X-Forwarded-For: 192.0.2.7\r\n"
        for (wire, code) in [(post(from + "Origin: \(origin)\r\n"), 200), (post(from), 403), (post("Origin: \(origin)\r\n"), 400),
                             (post(from + "X-Forwarded-For: 10.0.0.1\r\nOrigin: \(origin)\r\n"), 400),
                             ("GET /site/v1/me HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\(from)\r\n", 401),
                             ("GET /admin HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\(from)\r\n", 404)] {
            let answer = await PublicEntranceTests.talk(socket.path, wire)
            XCTAssertTrue(answer.hasPrefix("HTTP/1.1 \(code) "), answer)
            for (name, value) in PublicEntrance.headers { XCTAssertTrue(answer.contains("\(name): \(value)\r\n"), "\(code) \(name)") }
            XCTAssertEqual(answer.components(separatedBy: "set-cookie: __Host-").count, code == 200 ? 3 : 1)
        }
    }
    #endif
}
