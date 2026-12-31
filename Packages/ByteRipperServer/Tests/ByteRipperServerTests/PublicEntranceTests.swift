import CASService
import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerAuth
import XCTest
@testable import ByteRipperServer

/// The public entrance (`Design/SERVER_ACCOUNTS.md` §9): what it serves, to
/// whom, and that all else is not there. The server's own routes and accounts
/// on a store in a temporary folder; no Ghidra is started.
final class PublicEntranceTests: XCTestCase {
    private var directory: URL!
    private var authorizer: ServerAuthorizer!
    private var store: ContentStore!
    private var all: HTTPRouter!
    private var entrance: HTTPRouter!
    private var host: GhidraHost!
    private var book: EntranceBook!

    override func setUpWithError() throws {
        // Short: a socket's path has 108 bytes.
        directory = URL(fileURLWithPath: "/tmp/pe-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try ServerSchema.open(in: directory)
        authorizer = try ServerAuthorizer(database: database)
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        let cas = try CASService(store: store)
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("GhidraProjects"),
                                                   ghidraHome: directory.appendingPathComponent("none"), holder: "local",
                                                   books: try ReviewBooks(database: database)),
                              writer: store)
        all = cas.routes()
        all.merge(GhidraRoutes.routes(host: host, published: {}))
        all.add("GET", "/admin/login", access: .open) { _ in .json(["page": true]) }
        book = EntranceBook(database: database)
        entrance = try PublicEntrance.router(cas: cas, all: all, ghidra: host, tokens: authorizer.tokens, book: book)
    }

    override func tearDown() {
        authorizer = nil
        book = nil
        host = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func secret(_ login: String, _ level: AccessLevel, _ rights: Set<HTTPRight> = [.casRead],
                        role: Role = .user) throws -> String {
        let account = try authorizer.accounts.add(login: login, name: "", role: role, level: level,
                                                  temporaryPassword: "correct horse")
        return try authorizer.tokens.add(name: "mac-\(login)", rights: rights, account: account).secret
    }

    private func ask(_ router: HTTPRouter, _ method: String, _ path: String, _ principal: HTTPPrincipal,
                     body: Data = Data()) async -> HTTPResponse {
        var request = HTTPRequest(method: method, path: path, query: [:], headers: [:], body: body, peer: "192.0.2.1")
        request.principal = principal
        return await router.handle(request)
    }

    /// The table is the whole of it: each route is written here a second time,
    /// so that one added to the entrance is added twice, by somebody who means it.
    func testTheTableOfRoutes() {
        XCTAssertEqual(PublicEntrance.routes.map { "\($0.method) \($0.pattern)" }.sorted(), [
            "GET /cas/v1/analyses", "GET /cas/v1/analyses/:module", "GET /cas/v1/changes", "GET /cas/v1/guids",
            "GET /cas/v1/heartbeat", "GET /cas/v1/hello", "GET /cas/v1/library", "GET /cas/v1/library/history/:id",
            "GET /cas/v1/objects/:sha", "GET /cas/v1/objects/:sha/index", "GET /cas/v1/objects/:sha/root",
            "GET /cas/v1/registers", "GET /cas/v1/registers/:chip", "GET /cas/v1/reviews/:module",
            "GET /cas/v1/translations", "GET /cas/v1/translations/:module",
            "GET /ghidra/v1/issues/mine", "POST /cas/v1/objects/parts", "POST /ghidra/v1/catalog",
            "POST /ghidra/v1/issues", "POST /ghidra/v1/issues/:id/confirm",
        ])
        XCTAssertThrowsError(try all.only([("GET", "/cas/v1/nothing")]))
        // Drafts of translations are not the readers'.
        XCTAssertNil(entrance.route(method: "POST", path: "/ghidra/v1/translations"))
    }

    func testATokenIsAnAccountsAndNoAdministrators() async throws {
        final class Lines: @unchecked Sendable { var all: [String] = [], told: [String] = [], time = 0.0 }
        let lines = Lines()
        let door = PublicAuthorizer(tokens: authorizer.tokens, limits: EntranceLimits(book: book, now: { lines.time }),
                                    misplaced: { lines.told.append("\($0) \($1)") }, log: { lines.all.append($0) })
        func enter(_ secret: String?) throws -> HTTPPrincipal {
            try door.principal(for: HTTPRequest(method: "GET", path: "/cas/v1/hello", query: [:],
                                                headers: secret.map { ["authorization": "Bearer \($0)"] } ?? [:], body: Data()))
        }
        _ = try secret("root", .review, [.admin], role: .admin)
        let boss = try authorizer.tokens.add(name: "boss", rights: [.admin],
                                             account: XCTUnwrap(authorizer.accounts.all().first { $0.login == "root" })).secret
        let nobodys = try authorizer.tokens.add(name: "script", rights: [.casRead]).secret
        var said: Set<String> = []
        for refused in [nil, "no such token", boss, nobodys] {
            XCTAssertThrowsError(try enter(refused)) {
                XCTAssertEqual(($0 as? HTTPError)?.status.code, 401)
                said.insert(($0 as? HTTPError)?.message ?? "")
            }
        }
        XCTAssertEqual(said.count, 1, "\(said)")
        XCTAssertEqual(lines.all.count, 2)
        XCTAssertFalse(lines.all.joined().contains(boss) || lines.all.joined().contains(nobodys))

        // The console hears of each once a day.
        XCTAssertEqual(lines.told, ["root/boss admin", "script no_account"])
        XCTAssertThrowsError(try enter(boss))
        XCTAssertEqual(lines.told.count, 2)
        lines.time = 86_400
        XCTAssertThrowsError(try enter(boss))
        XCTAssertEqual(lines.told.last, "root/boss admin")
        // Also once the address has had its share.
        for _ in 0..<40 { XCTAssertThrowsError(try enter(nil)) }
        XCTAssertThrowsError(try enter(nobodys)) { XCTAssertEqual(($0 as? HTTPError)?.status.code, 429) }
        XCTAssertEqual(lines.told.last, "script no_account")
        lines.time += 60

        let ada = try enter(try secret("ada", .review, [.casRead, .casWrite, .ghidraUse, .agent]))
        XCTAssertEqual(ada.rights, [.casRead])
        XCTAssertTrue(ada.readOnly)
        for (principal, word) in [(ada, "reading"), (try enter(try secret("eve", .read)), "none")] {
            for path in ["hello", "changes"] {
                let told = await ask(entrance, "GET", "/cas/v1/\(path)", principal)
                let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: told.body) as? [String: Any])
                XCTAssertTrue(answer.values.contains { $0 as? String == word }, "\(path): \(answer)")
            }
        }
    }

    /// A module's own image is an object of the store under the hash every list
    /// names. None of the three routes gives it; what the review made, they do.
    func testAModulesImageIsNotGiven() async throws {
        let image = Data([0x4D, 0x5A, 0x90, 0x00, 0x03]) + Data(repeating: 0, count: 200)
        let module = SHA256Digest(data: image)
        try store.putModuleBytes(image, module: module)
        let text = Data("# What it does\n".utf8), document = SHA256Digest(data: text)
        try store.putObject(text)
        let reader = HTTPPrincipal(id: "a", name: "a", rights: [.casRead], account: "a")
        let missing = SHA256Digest(data: Data("nothing".utf8))
        let names = try JSONEncoder().encode(ServedStoreProtocol.Parts(sha256: [module, document, missing]))

        for (router, given) in [(all!, true), (entrance!, false)] {
            // It says of itself what it does.
            let hello = await ask(router, "GET", "/cas/v1/hello", reader)
            XCTAssertEqual(try JSONDecoder().decode(ServedStoreProtocol.Hello.self, from: hello.body).givesModules, given)
            for method in ["GET", "HEAD"] {
                let whole = await ask(router, method, "/cas/v1/objects/\(module.hex)", reader)
                XCTAssertEqual(whole.status.code, given ? 200 : 404)
                XCTAssertEqual(whole.body == image, given && method == "GET")
            }
            let root = await ask(router, "GET", "/cas/v1/objects/\(module.hex)/root", reader)
            XCTAssertEqual(root.status.code, 404)
            let shown = await ask(router, "GET", "/cas/v1/objects/\(document.hex)", reader)
            XCTAssertEqual(shown.body, text)
            let parts = await ask(router, "POST", "/cas/v1/objects/parts", reader, body: names)
            XCTAssertEqual(parts.status.code, 200)
            // Name, length, file, for each: the length of the first says it.
            let length = parts.body.dropFirst(64).prefix(8).reduce(0) { $0 << 8 | Int($1) }
            XCTAssertEqual(length > 0, given)
        }
        // A module by its name in the store, whatever its bytes look like.
        for folder in [store.analysesURL, store.reviewsURL] {
            let plain = Data("a module of plain text, \(folder.lastPathComponent)".utf8), named = SHA256Digest(data: plain)
            try store.putModuleBytes(plain, module: named)
            let before = await ask(entrance, "GET", "/cas/v1/objects/\(named.hex)", reader)
            XCTAssertEqual(before.status.code, 200)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(named.hex), withIntermediateDirectories: true)
            for path in ["", "/root"] {
                let closed = await ask(entrance, "GET", "/cas/v1/objects/\(named.hex)\(path)", reader)
                XCTAssertEqual(closed.status.code, 404, path)
            }
            let parts = await ask(entrance, "POST", "/cas/v1/objects/parts", reader,
                                  body: try JSONEncoder().encode(ServedStoreProtocol.Parts(sha256: [named])))
            XCTAssertEqual(parts.body.count, 64 + 8)
        }
        // Answered as an object the store does not have.
        let refused = await ask(entrance, "GET", "/cas/v1/objects/\(module.hex)", reader)
        let absent = await ask(entrance, "GET", "/cas/v1/objects/\(missing.hex)", reader)
        XCTAssertEqual(String(decoding: refused.body, as: UTF8.self).replacingOccurrences(of: module.hex, with: "X"),
                       String(decoding: absent.body, as: UTF8.self).replacingOccurrences(of: missing.hex, with: "X"))
    }

    /// An index is made for what a module's analyses or revisions name, and
    /// for nothing else; parts have a bound.
    func testWhatAReaderMayHaveMade() async throws {
        let reader = HTTPPrincipal(id: "a", name: "a", rights: [.casRead], account: "a")
        let text = Data("# An object\n".utf8), object = SHA256Digest(data: text)
        try store.putObject(text)
        let files = { try FileManager.default.subpathsOfDirectory(atPath: self.store.root.path).count }
        let before = try files()
        var request = HTTPRequest(method: "GET", path: "/cas/v1/objects/\(object.hex)/index",
                                  query: ["module": SHA256Digest(data: Data("m".utf8)).hex])
        request.principal = reader
        let index = await entrance.handle(request)
        XCTAssertEqual(index.status.code, 404)
        XCTAssertEqual(try files(), before)

        XCTAssertEqual(entrance.route(method: "POST", path: "/cas/v1/objects/parts")?.maxBodyBytes, 128 << 10)
        XCTAssertNil(all.route(method: "POST", path: "/cas/v1/objects/parts")?.maxBodyBytes)
        // Text that does not compress, a megabyte and a half in base64 each.
        let names = try (0..<16).map { _ in
            var bytes = Data(count: 1 << 20)
            for at in stride(from: 0, to: bytes.count, by: 8) {
                withUnsafeBytes(of: UInt64.random(in: 0 ... .max)) { bytes.replaceSubrange(at..<(at + 8), with: $0) }
            }
            return try store.putObject(bytes.base64EncodedData())
        }
        func parts(_ count: Int) async throws -> Int {
            await ask(entrance, "POST", "/cas/v1/objects/parts", reader,
                      body: try JSONEncoder().encode(ServedStoreProtocol.Parts(sha256: Array(names.prefix(count))))).status.code
        }
        let some = try await parts(8), many = try await parts(16)
        XCTAssertEqual([some, many], [200, 413])
    }

    /// An account's open reports have a limit at the entrance, over all its
    /// tokens; a closed one makes room, and another account's do not count.
    func testAnAccountsOpenReportsHaveALimit() async throws {
        let host = try XCTUnwrap(host), book = try XCTUnwrap(host.issues)
        let ada = try authorizer.accounts.add(login: "ada", name: "", role: .user, level: .analyse, temporaryPassword: "correct horse")
        let secrets = try ["one", "two"].map { try authorizer.tokens.add(name: $0, rights: [.casRead], account: ada).secret }
        let bob = try secret("bob", .analyse)
        func report(_ router: HTTPRouter, _ secret: String) async throws -> Int {
            let principal = try XCTUnwrap(try authorizer.tokens.principal(for: secret))
            return await ask(router, "POST", "/ghidra/v1/issues", principal,
                             body: try JSONEncoder().encode(IssueBook.Report(tool: "t", expected: "e"))).status.code
        }
        var last = ""
        for _ in 0..<(self.book.limit(.openReports, of: ada.id) - 1) {
            last = try await book.report(.init(tool: "t", expected: "e"), by: "token ada/one").id
        }
        let taken = try await report(entrance, secrets[1])
        let refused = try await report(entrance, secrets[0]), inside = try await report(all, secrets[0])
        let anothers = try await report(entrance, bob)
        XCTAssertEqual([taken, refused, inside, anothers], [200, 429, 200, 200])
        for id in [last, try await book.list()[1].id] { _ = try await book.setStatus(id, .noChange, by: "root", note: "no") }
        let again = try await report(entrance, secrets[0]), full = try await report(entrance, secrets[1])
        XCTAssertEqual([again, full], [200, 429])
        XCTAssertEqual(self.book.today(of: ada.id)?.used.refused, ["open_reports": 2])
        XCTAssertEqual(self.book.today(of: ada.id)?.tokens.count, 2)
        try self.book.set([.openReports: 101], for: ada.id)
        let more = try await report(entrance, secrets[1])
        XCTAssertEqual(more, 200)
    }

    /// Words that came in from outside are marked for whoever reads the board:
    /// a report, and a confirmation's note on one made inside.
    func testWordsFromOutsideAreMarked() async throws {
        let book = try XCTUnwrap(host?.issues)
        let ada = try authorizer.accounts.add(login: "ada", name: "", role: .user, level: .analyse, temporaryPassword: "correct horse")
        let token = try authorizer.tokens.add(name: "one", rights: [.casRead], account: ada).secret
        let principal = try XCTUnwrap(try authorizer.tokens.principal(for: token))
        func send(_ router: HTTPRouter, _ path: String, _ body: some Encodable) async throws -> IssueBook.Issue {
            let answer = await ask(router, "POST", "/ghidra/v1/issues\(path)", principal, body: try JSONEncoder().encode(body))
            XCTAssertEqual(answer.status.code, 200)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(IssueBook.Issue.self, from: answer.body)
        }
        let report = IssueBook.Report(tool: "t", expected: "e")
        let outside = try await send(entrance, "", report), inside = try await send(all, "", report)
        XCTAssertEqual([outside.outside, inside.outside], [true, nil])
        for (router, note, marked) in [(all, "still", nil), (entrance, nil, nil), (entrance, "still", true)] as [(HTTPRouter, String?, Bool?)] {
            let id = try await send(all, "", report).id
            _ = try await book.setStatus(id, .awaitingConfirmation, by: "root", note: "fixed")
            let answered = try await send(router, "/\(id)/confirm", IssueBook.Confirmation(works: note == nil, note: note))
            XCTAssertEqual(answered.outside, marked)
            let kept = await book.list(all: true).first { $0.id == id }
            XCTAssertEqual(kept?.outside, marked)
        }
    }

    /// Whose a thing is, is nobody else's to learn: every refusal that speaks of
    /// one thing, asked for as the wrong account, is the answer for a thing that
    /// is not there. Inside, a report's reporter is named.
    func testWhatIsAnothersIsNotThere() async throws {
        let site = try PublicEntrance.site(origin: "https://x.example", authorizer: authorizer, book: book, ghidra: host, log: { _ in })
        let entrance = try PublicEntrance.router(cas: CASService(store: store), all: all, ghidra: host, tokens: authorizer.tokens,
                                                 book: book, site: site)
        func account(_ login: String) throws -> (token: HTTPPrincipal, session: HTTPPrincipal) {
            let account = try authorizer.accounts.add(login: login, name: "", role: .user, level: .analyse, temporaryPassword: "correct horse")
            try authorizer.accounts.changePassword(account.id, from: "correct horse", to: "battery staple")
            let secret = try authorizer.tokens.add(name: "one", rights: [.casRead], account: account).secret
            return (try XCTUnwrap(try authorizer.tokens.principal(for: secret)),
                    HTTPPrincipal(id: EntranceBook.site, name: login, rights: [], account: account.id, login: login,
                                  readOnly: true, mayAnalyse: false))
        }
        let ada = try account("ada"), bob = try account("bob"), report = try JSONEncoder().encode(IssueBook.Report(tool: "t", expected: "e"))
        let made = await ask(entrance, "POST", "/ghidra/v1/issues", ada.token, body: report)
        XCTAssertEqual(made.status.code, 200)
        let listed = await host.issues?.list(all: true), id = try XCTUnwrap(listed?.first?.id), missing = "00000000"
        let confirmation = try JSONEncoder().encode(IssueBook.Confirmation(works: true, note: nil))

        func same(_ method: String, _ path: (String) -> String, _ theirs: String, as principal: HTTPPrincipal, body: Data = Data(),
                  line: UInt = #line) async {
            let anothers = await ask(entrance, method, path(theirs), principal, body: body)
            let none = await ask(entrance, method, path(missing), principal, body: body)
            func words(_ answer: HTTPResponse, _ id: String) -> String {
                String(decoding: answer.body, as: UTF8.self).replacingOccurrences(of: id, with: "ID")
            }
            XCTAssertEqual(none.status.code, 404, line: line)
            XCTAssertEqual(anothers.status.code, none.status.code, line: line)
            XCTAssertEqual(words(anothers, theirs), words(none, missing), line: line)
            XCTAssertFalse(words(anothers, theirs).contains("ada"), line: line)
        }
        for state in [IssueBook.Status.investigating, .awaitingConfirmation] {
            _ = try await host.issues?.setStatus(id, state, by: "root", note: "a note")
            await same("POST", { "/ghidra/v1/issues/\($0)/confirm" }, id, as: bob.token, body: confirmation)
        }
        await same("GET", { "/site/v1/issues/\($0)" }, id, as: bob.session)
        await same("POST", { "/site/v1/tokens/\($0)/rotate" }, ada.token.id, as: bob.session)
        await same("POST", { "/site/v1/tokens/\($0)/revoke" }, ada.token.id, as: bob.session)
        // A token of bob's that went to ada keeps its name.
        let bobs = try XCTUnwrap(try authorizer.accounts.all().first { $0.login == "bob" }),
            adas = try XCTUnwrap(try authorizer.accounts.all().first { $0.login == "ada" })
        let given = try authorizer.tokens.add(name: "old", rights: [.casRead], account: bobs).token
        try authorizer.tokens.give(given.id, to: adas.id)
        let refused = await ask(entrance, "POST", "/site/v1/tokens", bob.session, body: Data(#"{"name":"old"}"#.utf8))
        XCTAssertEqual(refused.status.code, 409)
        XCTAssertTrue(String(decoding: refused.body, as: UTF8.self).contains("this name cannot be taken: choose another"))
        let own = await ask(entrance, "GET", "/site/v1/issues/\(id)", ada.session)
        XCTAssertEqual(own.status.code, 200, "the session of the case is one the site takes")
        let inside = await ask(all, "POST", "/ghidra/v1/issues/\(id)/confirm", bob.token, body: confirmation)
        XCTAssertEqual(inside.status.code, 403)
        XCTAssertTrue(String(decoding: inside.body, as: UTF8.self).contains("only its reporter"))
    }

    func testTheSenderIsOneAddress() {
        func sender(_ text: String?) -> String? {
            PublicEntrance.client(of: HTTPRequest(method: "GET", path: "/", query: [:],
                                                  headers: text.map { ["x-forwarded-for": $0] } ?? [:], body: Data()))
        }
        XCTAssertEqual(sender("192.0.2.7"), "192.0.2.7")
        XCTAssertEqual(sender("2001:db8::1"), "2001:db8::1")
        for wrong in [nil, "", "192.0.2.7, 10.0.0.1", "bserver", "192.0.2.7:443", "[2001:db8::1]", "fe80::1%eth0"] {
            XCTAssertNil(sender(wrong), wrong ?? "none")
        }
    }

    func testTheSocketsFolderIsTheServersAlone() throws {
        let made = directory.appendingPathComponent("made/p.sock"), open = directory.appendingPathComponent("open/p.sock")
        try PublicEntrance.prepareFolder(of: made)
        try PublicEntrance.prepareFolder(of: made)
        let folder = open.deletingLastPathComponent().path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for mode in [0o755, 0o750, 0o701] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder)
            XCTAssertThrowsError(try PublicEntrance.prepareFolder(of: open)) { XCTAssertTrue("\($0)".contains("mode 700"), "\($0)") }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        try PublicEntrance.prepareFolder(of: open)
        // A link to a closed folder is not that folder: what it names can change.
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: open.deletingLastPathComponent())
        XCTAssertThrowsError(try PublicEntrance.prepareFolder(of: link.appendingPathComponent("p.sock")))
    }

    func testThereIsNoneUnlessItIsNamed() throws {
        guard case .serve(let plain) = try ServerCommand.parse(["serve", "--no-config"]),
              case .serve(let named) = try ServerCommand.parse(["serve", "--no-config", "--public-socket", "/run/x/p.sock"])
        else { return XCTFail("not a serve") }
        XCTAssertNil(plain.publicSocket)
        XCTAssertEqual(named.publicSocket?.path, "/run/x/p.sock")
    }

    #if os(Linux)
    /// Over the socket itself, as the proxy speaks: several clients' requests
    /// on one connection, each judged by itself.
    func testOverTheSocket() async throws {
        let path = directory.appendingPathComponent("p.sock")
        let server = PublicEntrance.server(socket: path, router: entrance, tokens: authorizer.tokens, book: book, log: { _ in })
        try await server.start()
        defer { server.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)

        let ada = "Authorization: Bearer \(try secret("ada", .review, [.casRead, .casWrite, .ghidraUse]))\r\n"
        let from = "Host: x\r\nX-Forwarded-For: 192.0.2.7\r\n"
        func statuses(_ requests: [String]) async -> (codes: [Int], text: String) {
            let last = requests.count - 1
            let wire = requests.enumerated().map { "\($1)\($0 == last ? "Connection: close\r\n" : "")\r\n" }.joined()
            let text = await Self.talk(path.path, wire)
            let codes = text.components(separatedBy: "HTTP/1.1 ").dropFirst().compactMap { Int($0.prefix(3)) }
            return (codes, text)
        }
        // One connection: a known client, a stranger, the known one again.
        let mixed = await statuses(["GET /cas/v1/hello HTTP/1.1\r\n\(from)\(ada)", "GET /cas/v1/hello HTTP/1.1\r\n\(from)",
                                    "GET /cas/v1/guids HTTP/1.1\r\n\(from)\(ada)"])
        XCTAssertEqual(mixed.codes, [200, 401, 200], mixed.text)
        XCTAssertTrue(mixed.text.contains("\"reading\""), mixed.text)
        // What is not in the table is not there, token or none, and says no more.
        for line in ["GET /admin", "GET /admin/login", "POST /mcp", "GET /cas/v1/verify", "POST /cas/v1/export", "GET /cas/v1/refs",
                     "PUT /cas/v1/objects/\(String(repeating: "a", count: 64))", "GET /ghidra/v1/modules", "GET /ghidra/v1/issues",
                     "DELETE /ghidra/v1/leases/x", "GET /ghidra/v1/kit", "GET /", "GET /cas/v1/hello/x", "POST /cas/v1/hello",
                     "GET //admin/login"] {
            let answers = await statuses(["\(line) HTTP/1.1\r\n\(from)\(ada)", "\(line) HTTP/1.1\r\n\(from)"])
            XCTAssertEqual(answers.codes, [404, 404], line)
        }
        // Without a sender, or with two, nothing is answered but that.
        let unnamed = await statuses(["GET /cas/v1/hello HTTP/1.1\r\nHost: x\r\n\(ada)"])
        XCTAssertEqual(unnamed.codes, [400])
        let two = await statuses(["GET /cas/v1/hello HTTP/1.1\r\n\(from)X-Forwarded-For: 10.0.0.1\r\n\(ada)"])
        XCTAssertEqual(two.codes, [400])

        // The limits, as a client meets them.
        var sizes = EntranceLimits.Sizes()
        (sizes.held, sizes.strangers) = (0, 1)
        let strict = PublicEntrance.server(socket: directory.appendingPathComponent("s.sock"), router: entrance,
                                           tokens: authorizer.tokens, book: book, limits: EntranceLimits(sizes, book: book), log: { _ in })
        try await strict.start()
        defer { strict.stop() }
        let known = "GET /cas/v1/hello HTTP/1.1\r\n\(from)\(ada)", stranger = "GET /cas/v1/hello HTTP/1.1\r\n\(from)"
        let wire = [stranger, stranger, known, known, known].map { $0 + "\r\n" }.joined()
        let limited = await Self.talk(directory.appendingPathComponent("s.sock").path, wire, answers: 5)
        XCTAssertEqual(limited.components(separatedBy: "HTTP/1.1 ").dropFirst().compactMap { Int($0.prefix(3)) },
                       [401, 429, 429, 429, 429], limited)
        XCTAssertTrue(limited.contains("retry-after:"), limited)

        // Started again over the socket a killed run left behind.
        let second = PublicEntrance.server(socket: path, router: entrance, tokens: authorizer.tokens, book: book, log: { _ in })
        try await second.start()
        second.stop()
    }

    /// With as many connections open as are allowed a further one is closed
    /// unanswered; once one has gone there is room again.
    func testTheSocketsConnectionsAreCounted() async throws {
        let path = directory.appendingPathComponent("c.sock").path
        var configuration = HTTPServer.Configuration(port: 0, token: "s3cret")
        configuration.socket = path
        configuration.connections = 1
        let server = HTTPServer(configuration: configuration, router: entrance)
        try await server.start()
        defer { server.stop() }
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let held = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(held, 0)
        try await Task.sleep(nanoseconds: 200_000_000)
        signal(SIGPIPE, SIG_IGN)
        let asked = "GET /cas/v1/hello HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        let refused = await Self.talk(path, asked)
        XCTAssertEqual(refused, "")
        close(fd)
        try await Task.sleep(nanoseconds: 200_000_000)
        let answered = await Self.talk(path, asked)
        XCTAssertTrue(answered.hasPrefix("HTTP/1.1 401"), answered)
    }

    static func talk(_ path: String, _ text: String, answers: Int = .max) async -> String {
        await Task.detached {
            let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            defer { close(fd) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else { return "not connected: \(errno)" }
            var limit = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            _ = text.withCString { write(fd, $0, strlen($0)) }
            var answer = "", buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                guard count > 0 else { return answer }
                answer += String(decoding: buffer[0..<count], as: UTF8.self)
                if answer.components(separatedBy: "HTTP/1.1 ").count > answers { return answer }
            }
        }.value
    }
    #endif
}
