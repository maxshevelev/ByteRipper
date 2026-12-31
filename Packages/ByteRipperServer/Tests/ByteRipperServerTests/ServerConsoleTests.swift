import AgentKit
import CodeAnalysis
import DumpHost
import Foundation
import GhidraHost
import ServerDatabase
import HTTPService
import PlatformKit
import ServerAuth
@testable import ServerConsole
@testable import ServerMCP
import XCTest
@testable import ByteRipperServer
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The console over loopback (`Design/SERVER_HEADLESS_PLAN.md` §5, §8,
/// phase 7): the shell open and its data behind a session, sign-in and its
/// cookies, CSRF on every change, `Host` and `Origin` on every `/admin` path,
/// and the documents, tokens and activity as the operator sees them.
@MainActor
final class ServerConsoleTests: XCTestCase {
    private var directory: URL!
    private var dumps: URL!
    private var server: Server!
    private var base: URL!
    private var admin = ""
    private var app = ""
    private var reader = ""

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ServerConsoleTests-\(UUID().uuidString)", isDirectory: true)
        dumps = directory.appendingPathComponent("dumps", isDirectory: true)
        try FileManager.default.createDirectory(at: dumps, withIntermediateDirectories: true)
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        admin = try tokens.add(name: "admin", rights: TokenPreset.admin.rights).secret
        app = try tokens.add(name: "studio", rights: TokenPreset.app.rights).secret
        reader = try tokens.add(name: "reader", rights: TokenPreset.reader.rights).secret
        let accounts = try AccountStore(database: try ServerSchema.open(in: directory))
        _ = try accounts.addFirstAdministrator(login: "max", name: "Max", password: Self.password)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        // `sun_path` holds 104 bytes: a socket in /tmp, not under the test folder.
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        server = Server(configuration: configuration, log: { _ in })
        let port = try await server.start()
        base = URL(string: "http://127.0.0.1:\(port)")!
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - A browser

    /// What a browser holds after signing in: the two cookies, sent back by
    /// hand — the session never touches the shared cookie store.
    private struct Signed {
        var session: String
        var csrf: String
        var cookie: String { "\(AdminCookie.session)=\(session); \(AdminCookie.csrf)=\(csrf)" }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }()

    private func call(_ method: String, _ path: String, signed: Signed? = nil, csrf: Bool = true,
                      bearer: String? = nil, json: Any? = nil, body: Data? = nil,
                      headers: [String: String] = [:]) async throws -> (status: Int, body: JSONValue?, response: HTTPURLResponse) {
        var request = URLRequest(url: URL(string: path, relativeTo: base)!)
        request.httpMethod = method
        if let signed {
            request.setValue(signed.cookie, forHTTPHeaderField: "Cookie")
            if csrf { request.setValue(signed.csrf, forHTTPHeaderField: "X-CSRF-Token") }
        }
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let body {
            request.httpBody = body
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await Self.session.data(for: request)
        let http = response as! HTTPURLResponse
        return (http.statusCode, try? JSONValue.parse(data), http)
    }

    private nonisolated static let password = "correct horse"

    private func signIn(_ login: String = "max", _ password: String = password) async throws -> Signed {
        let answer = try await call("POST", "/admin/login", json: ["login": login, "password": password])
        XCTAssertEqual(answer.status, 200, "\(String(describing: answer.body))")
        return try signed(by: answer.response)
    }

    private func signed(by response: HTTPURLResponse) throws -> Signed {
        let fields = response.allHeaderFields as? [String: String] ?? [:]
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: base.appendingPathComponent("admin"))
        let session = try XCTUnwrap(cookies.first { $0.name == AdminCookie.session })
        let csrf = try XCTUnwrap(cookies.first { $0.name == AdminCookie.csrf })
        XCTAssertTrue(session.isHTTPOnly, "the session is out of a script's reach")
        XCTAssertFalse(csrf.isHTTPOnly, "the page reads the CSRF value to send it back")
        XCTAssertEqual(session.path, "/admin")
        // The header and not `expiresDate`, which Linux leaves out for Max-Age.
        XCTAssertTrue(fields["Set-Cookie"]?.contains("Max-Age=") == true, "the browser keeps the session after it closes")
        return Signed(session: session.value, csrf: csrf.value)
    }

    // MARK: - The door

    /// The shell is open and holds no data; every answer with data needs the
    /// session (§5: a test asserts the API without one is a 401).
    func testTheShellIsOpenAndTheDataIsNot() async throws {
        let status = try await call("GET", "/admin/api/status")
        XCTAssertEqual(status.status, 401)
        for page in Console.pages {
            let shell = try await call("GET", page)
            XCTAssertEqual(shell.status, 200, page)
            XCTAssertEqual(shell.response.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
            XCTAssertNotNil(shell.response.value(forHTTPHeaderField: "Content-Security-Policy"))
            XCTAssertEqual(shell.response.value(forHTTPHeaderField: "X-Frame-Options"), "DENY")
        }
        let script = try await call("GET", "/admin/assets/console.js")
        XCTAssertEqual(script.status, 200)
        let status1 = try await call("GET", "/admin/api/documents").status
        XCTAssertEqual(status1, 401)
        let status2 = try await call("GET", "/admin/anything").status
        XCTAssertEqual(status2, 401, "no page answers for a name it does not list")
    }

    /// A login and a password sign in, a token does not; the session reads,
    /// and a change needs its CSRF token as well. The cookie opens nothing
    /// outside `/admin`.
    func testSignInAndCSRF() async throws {
        let wrong = try await call("POST", "/admin/login", json: ["login": "max", "password": "not the one"])
        XCTAssertEqual(wrong.status, 401)
        let byToken = try await call("POST", "/admin/login", json: ["token": admin])
        XCTAssertTrue("\(String(describing: byToken.body))".contains("Reload it"), "an earlier build's page")
        XCTAssertEqual(byToken.status, 400)
        let again = try await call("POST", "/admin/setup",
                                   json: ["token": admin, "login": "eve", "password": Self.password])
        XCTAssertEqual(again.status, 409, "there is an administrator")
        let welcome = try await call("GET", "/admin/api/welcome")
        XCTAssertEqual(welcome.body, ["set_up": true])

        let signed = try await signIn()
        let session = try await call("GET", "/admin/api/session", signed: signed)
        XCTAssertEqual(session.body?["name"]?.stringValue, "Max")
        XCTAssertEqual(session.body?["role"]?.stringValue, "admin")
        let unguarded = try await call("POST", "/admin/api/uploads?name=x.bin", signed: signed, csrf: false, body: Data([1]))
        XCTAssertEqual(unguarded.status, 403, "a change without the CSRF token")
        let store = try await call("GET", "/cas/v1/hello", signed: signed)
        XCTAssertEqual(store.status, 401, "the console's cookie is no key to the store")

        let out = try await call("POST", "/admin/logout", signed: signed)
        XCTAssertEqual(out.status, 200)
        let status3 = try await call("GET", "/admin/api/session", signed: signed).status
        XCTAssertEqual(status3, 401)
    }

    /// The router reads `//admin` as `/admin`, so the screen has to as well.
    func testAConsolePathWrittenOtherwiseIsScreened() {
        let names = ConsoleNames(listens: ["127.0.0.1"], serverNames: [], interfaces: { [] })
        for path in ["/admin", "//admin", "//admin/api/welcome", "/admin//login", "///admin/login"] {
            XCTAssertNotNil(names.screen(HTTPRequest(method: "GET", path: path, headers: ["host": "evil.example"])), path)
        }
        for path in ["/administrator", "/cas/v1/hello", "/cas/admin", "/"] {
            XCTAssertNil(names.screen(HTTPRequest(method: "GET", path: path, headers: ["host": "evil.example"])), path)
        }
    }

    /// Behind an HTTPS proxy the browser is told to send the cookies over
    /// HTTPS alone; on a private network's plain HTTP it would drop such ones.
    func testTheCookiesAreSecureBehindHTTPS() async throws {
        let account = ["login": "max", "password": Self.password]
        for (proto, secure) in [("https", true), ("http", false), (nil, false)] as [(String?, Bool)] {
            let answer = try await call("POST", "/admin/login", json: account,
                                        headers: proto.map { ["X-Forwarded-Proto": $0] } ?? [:])
            XCTAssertEqual(answer.status, 200)
            let set = try XCTUnwrap(answer.response.value(forHTTPHeaderField: "Set-Cookie"))
            XCTAssertEqual(set.components(separatedBy: "; Secure").count - 1, secure ? 2 : 0, set)
        }
    }

    /// Decision 19: a console request under a name this server does not
    /// own is refused before any route — the open sign-in first of all.
    func testAnUnlistedHostOrOriginIsRefused() async throws {
        let names = ConsoleNames(listens: ["127.0.0.1"], serverNames: ["studio.tail.ts.net"], interfaces: { [] })
        func head(_ path: String, _ headers: [String: String]) -> HTTPRequest {
            HTTPRequest(method: "POST", path: path, headers: headers)
        }
        XCTAssertNil(names.screen(head("/admin/login", ["host": "127.0.0.1:8765"])))
        XCTAssertNil(names.screen(head("/admin/login", ["host": "localhost:8765", "origin": "http://localhost:8765"])))
        XCTAssertNil(names.screen(head("/admin/login", ["host": "Studio.tail.ts.net.", "origin": "http://studio.tail.ts.net:8765"])))
        XCTAssertNil(names.screen(head("/admin/login", ["host": "[::1]:8765"])))
        XCTAssertNotNil(names.screen(head("/admin/login", ["host": "rebound.example:8765"])))
        XCTAssertNotNil(names.screen(head("/admin/login", [:])), "no Host at all")
        XCTAssertNotNil(names.screen(head("/admin/login", ["host": "127.0.0.1:8765", "origin": "http://evil.example"])))
        XCTAssertNotNil(names.screen(head("/admin/login", ["host": "127.0.0.1:8765", "origin": "null"])))
        XCTAssertNotNil(names.screen(head("/admin", ["host": "127.0.0.1", "sec-fetch-site": "cross-site"])))
        XCTAssertNil(names.screen(head("/cas/v1/hello", ["host": "rebound.example"])), "the roles are not the console's to guard")
        let wildcard = ConsoleNames(listens: ["0.0.0.0"], serverNames: [], interfaces: { ["192.168.1.20"] })
        XCTAssertNil(wildcard.screen(head("/admin", ["host": "192.168.1.20:8765"])))

        // Over the wire, with a Host header URLSession would not send.
        let port = base.port!
        let reply = try Self.raw("POST /admin/login HTTP/1.1\r\nHost: rebound.example:\(port)\r\n"
            + "Content-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}", port: port)
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 403"), reply)
    }

    /// One request over a plain TCP socket, its whole answer back.
    private static func raw(_ request: String, port: Int) throws -> String {
        let fd = socket(AF_INET, Platform.streamSocketType, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                POSIX.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw HTTPError(.internalError, "cannot connect") }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = request.withCString { write(fd, $0, strlen($0)) }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            answer.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: answer, as: UTF8.self)
    }

    // MARK: - What the console does

    /// Upload, the order, closing, deleting an upload — the registry's rules,
    /// through the routes. A dump is added only by upload: the console opens
    /// no path of the server's disk, lists no folder and reads no file again.
    func testDocumentsThroughTheConsole() async throws {
        let signed = try await signIn()
        let byPath = try await call("POST", "/admin/api/documents", signed: signed,
                                    json: ["path": dumps.appendingPathComponent("a.bin").path])
        XCTAssertEqual(byPath.status, 405, "no route opens a path: the documents are only listed")
        let browse = try await call("GET", "/admin/api/browse", signed: signed)
        XCTAssertEqual(browse.status, 404, "no route lists the server's folders")

        let first = try await call("POST", "/admin/api/uploads?name=a.bin", signed: signed,
                                   body: SyntheticDump.image(marker: 1))
        XCTAssertEqual(first.body?["id"]?.stringValue, "d1")
        let uploaded = try await call("POST", "/admin/api/uploads?name=board%20one&file=SPI_C22019.bin&note=Getac%20V110",
                                      signed: signed, body: SyntheticDump.image(marker: 2))
        XCTAssertEqual(uploaded.body?["id"]?.stringValue, "d2")
        let unnamed = try await call("POST", "/admin/api/uploads", signed: signed, body: Data([1]))
        XCTAssertEqual(unnamed.status, 400)
        // What the console itself refuses carries the console's headers too.
        XCTAssertEqual(unnamed.response.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNotNil(unnamed.response.value(forHTTPHeaderField: "Content-Security-Policy"))

        var list = try await call("GET", "/admin/api/documents", signed: signed)
        let rows = list.body?["documents"]?.arrayValue ?? []
        XCTAssertEqual(rows.map { $0["id"]?.stringValue }, ["d1", "d2"])
        XCTAssertEqual(rows[1]["name"]?.stringValue, "board one")
        XCTAssertEqual(rows[1]["file"]?.stringValue, "SPI_C22019.bin")
        XCTAssertEqual(rows[1]["note"]?.stringValue, "Getac V110")
        let described = try await call("POST", "/admin/api/documents/d1/describe", signed: signed,
                                       json: ["name": "Getac V110 EC", "note": "ITE 557102"])
        XCTAssertEqual(described.status, 200)
        let renamed = try await call("GET", "/admin/api/documents", signed: signed).body?["documents"]?.arrayValue?.first
        XCTAssertEqual(renamed?["name"]?.stringValue, "Getac V110 EC")
        XCTAssertEqual(renamed?["note"]?.stringValue, "ITE 557102")
        let nameless = try await call("POST", "/admin/api/documents/d1/describe", signed: signed, json: ["name": " "])
        XCTAssertEqual(nameless.status, 422)
        XCTAssertEqual(rows[1]["uploaded"], true)
        XCTAssertEqual(rows[0]["state"]?.stringValue, "open")
        XCTAssertNil(rows[0]["path"], "a document has no path to show")
        XCTAssertNil(list.body?["roots"])
        XCTAssertEqual(list.body?["used"]?["documents"], .count(2))
        let reopen = try await call("POST", "/admin/api/documents/d1/reopen", signed: signed).status
        XCTAssertEqual(reopen, 404, "an upload is never read again")

        let status5 = try await call("PUT", "/admin/api/documents/order", signed: signed, json: ["ids": ["d2", "d1"]]).status
        XCTAssertEqual(status5, 200)
        let status7 = try await call("DELETE", "/admin/api/documents/d2", signed: signed).status
        XCTAssertEqual(status7, 200)
        let status8 = try await call("DELETE", "/admin/api/documents/d1", signed: signed).status
        XCTAssertEqual(status8, 200)
        list = try await call("GET", "/admin/api/documents", signed: signed)
        XCTAssertEqual(list.body?["documents"]?.arrayValue?.count, 0)

        // Who uploaded and who deleted each is kept with the event log.
        let kept = try ActivityLog(database: ServerSchema.open(in: directory)).events()
            .filter { $0.kind.hasPrefix("document_") }
        XCTAssertEqual(kept.map(\.kind), ["document_add", "document_add", "document_delete", "document_delete"])
        XCTAssertEqual(kept.map(\.name), ["a.bin", "board one", "board one", "Getac V110 EC"])
        XCTAssertTrue(kept.allSatisfy { $0.by?.isEmpty == false && $0.by != "an administrator" }, "\(kept.map(\.by))")
        XCTAssertTrue(kept[2].reason?.hasPrefix("d2 · SPI_C22019.bin · ") == true, kept[2].reason ?? "nil")
    }

    func testTheLogIsKeptOnDiskAndRotated() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for number in 1...2 {
            let log = ServerLog(folder: folder, limit: 100, keep: 2)
            for line in 1...4 { log.write("run \(number) line \(line) " + String(repeating: "x", count: 40)) }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, ["server.1.log", "server.2.log", "server.log"])
        let last = try String(contentsOf: folder.appendingPathComponent("server.log"), encoding: .utf8)
        XCTAssertTrue(last.contains("run 2 line 4"), last)
        XCTAssertFalse(last.contains("run 2 line 3"), last)
    }

    /// A document shows the modules made from it, under the name it has or the
    /// file's, and who has one in work.
    @MainActor
    func testADocumentShowsItsModulesInWork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = DocumentRegistry(uploads: folder.appendingPathComponent("Uploads", isDirectory: true),
                                        file: folder.appendingPathComponent("documents.json"))
        try await registry.upload(SyntheticDump.image(marker: 1), name: "Board", file: "a.bin")
        try await registry.upload(SyntheticDump.image(marker: 2), name: "b.bin")
        let rows = Console.documents(registry, sources: [
            .init(module: "01", name: "BdsDxe", document: "a.bin", holder: "macbook"),
            .init(module: "02", name: "Other", document: "Board", holder: nil)
        ])["documents"]?.arrayValue ?? []
        XCTAssertEqual(rows[0]["modules"], .count(2))
        XCTAssertEqual(rows[0]["in_work"]?.arrayValue?.map { $0["name"]?.stringValue }, ["BdsDxe"])
        XCTAssertEqual(rows[0]["in_work"]?.arrayValue?.first?["holder"]?.stringValue, "macbook")
        XCTAssertEqual(rows[1]["modules"], .count(0))
        let without = Console.documents(registry)["documents"]?.arrayValue?.first
        XCTAssertNil(without?["modules"], "a server without Ghidra says nothing of modules")
    }

    /// The (i) on a catalogue row: the summary the route makes from the
    /// module's published description, so the console computes nothing. A
    /// module with no description answers that it has none.
    func testTheCatalogueSummaryRouteAnswersFromTheStore() async throws {
        let signed = try await signIn()
        // A module the store does not know answers that it has no summary.
        let unknown = SHA256Digest(data: Data("no-such-module".utf8)).hex
        let none = try await call("GET", "/admin/api/catalog/summary/\(unknown)", signed: signed)
        XCTAssertEqual(none.status, 200)
        XCTAssertTrue(none.body?["summary"]?.isNull == true, "no description, no summary")
        // The route reads this server's own store; a published description's
        // summary is made here, not in the console.
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let descDigest = try store.putObject(Data("# BdsDxe\n\nThe DXE core's driver.".utf8))
        let module = ModuleIdentity(sha256: SHA256Digest(data: Data("BdsDxe-bytes".utf8)), size: 12, name: "BdsDxe")
        let artifact = try JSONSerialization.data(withJSONObject: [
            "functions": [["entry": "0x10", "name": "Entry", "c": "void Entry(void) {}"]], "types": []])
        let recipe = AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java")
        _ = try store.putAnalysis(module: module, recipe: recipe, artifact: artifact,
                                  reading: AnalysisReading(rev: 1, description: descDigest))
        let answered = try await call("GET", "/admin/api/catalog/summary/\(module.sha256.hex)", signed: signed)
        XCTAssertEqual(answered.status, 200)
        XCTAssertEqual(answered.body?["summary"]?.stringValue, "The DXE core's driver.")
    }

    /// A secret is answered once, at making or rotating, never listed; the
    /// last admin token cannot be revoked, and a revocation ends its sessions.
    func testTokensThroughTheConsole() async throws {
        let signed = try await signIn()
        let made = try await call("POST", "/admin/api/tokens", signed: signed, json: ["name": "bench", "preset": "app"])
        XCTAssertEqual(made.body?["name"]?.stringValue, "max/bench")
        let secret = try XCTUnwrap(made.body?["secret"]?.stringValue)
        let id = try XCTUnwrap(made.body?["id"]?.stringValue)
        let listed = try await call("GET", "/admin/api/tokens", signed: signed)
        XCTAssertFalse(String(decoding: listed.body?.encoded() ?? Data(), as: UTF8.self).contains(secret),
                       "the list never carries a secret")
        let own = listed.body?["tokens"]?.arrayValue ?? []
        XCTAssertEqual(own.compactMap { $0["id"]?.stringValue }, [id], "the account's own")
        XCTAssertEqual(own.first?["rights"], ["cas.read", "cas.write", "ghidra.use"])
        let everybodys = try await call("GET", "/admin/api/tokens?all=1", signed: signed)
        XCTAssertEqual(everybodys.body?["tokens"]?.arrayValue?.count, 4)
        let twice = try await call("POST", "/admin/api/tokens", signed: signed, json: ["name": "bench", "preset": "reader"])
        XCTAssertEqual(twice.status, 409)

        let rotated = try await call("POST", "/admin/api/tokens/\(id)/rotate", signed: signed)
        XCTAssertNotEqual(rotated.body?["secret"]?.stringValue, secret)
        let old = try await call("GET", "/cas/v1/hello", bearer: secret).status
        XCTAssertEqual(old, 401, "the old secret is refused")
        let revoked = try await call("POST", "/admin/api/tokens/\(id)/revoke", signed: signed).status
        XCTAssertEqual(revoked, 200)
    }

    /// An account from its making to its end, as the administrator and the
    /// person see it.
    func testAnAccountThroughTheConsole() async throws {
        let max = try await signIn()
        let made = try await call("POST", "/admin/api/accounts", signed: max, json: ["login": "Ada", "role": "user"])
        XCTAssertEqual(made.status, 200, "\(String(describing: made.body))")
        let id = try XCTUnwrap(made.body?["account"]?["id"]?.stringValue)
        let temporary = try XCTUnwrap(made.body?["password"]?.stringValue)
        let taken = try await call("POST", "/admin/api/accounts", signed: max, json: ["login": "ada", "role": "user"])
        XCTAssertEqual(taken.status, 409)

        // The temporary password opens nothing but its own change.
        let first = try await signIn("ada", temporary)
        let before = try await call("GET", "/admin/api/session", signed: first)
        XCTAssertEqual(before.body?["must_change_password"], true)
        let early = try await call("GET", "/admin/api/tokens", signed: first).status
        XCTAssertEqual(early, 403)
        let changed = try await call("POST", "/admin/api/password", signed: first,
                                     json: ["old": temporary, "new": "battery staple"])
        XCTAssertEqual(changed.status, 200, "\(String(describing: changed.body))")
        let ended = try await call("GET", "/admin/api/session", signed: first).status
        XCTAssertEqual(ended, 401)
        let ada = try signed(by: changed.response)

        // A new account reads; at `analyse` its agent does too.
        XCTAssertEqual(made.body?["account"]?["level"], "read")
        let reading = try await call("GET", "/admin/api/tokens", signed: ada)
        XCTAssertEqual(reading.body?["presets"]?.objectValue?.keys.sorted(), ["reader"])
        let raised = try await call("POST", "/admin/api/accounts/\(id)", signed: max, json: ["level": "analyse"])
        XCTAssertEqual(raised.body?["account"]?["token_rights"], ["agent", "cas.read"])
        let presets = try await call("GET", "/admin/api/tokens", signed: ada)
        XCTAssertEqual(presets.body?["presets"]?.objectValue?.keys.sorted(), ["agent", "reader"])
        // A level nobody knows, and what a page of an earlier build sends.
        for wrong in [["level": "writer"], ["review": true]] as [[String: Any]] {
            let refused = try await call("POST", "/admin/api/accounts/\(id)", signed: max, json: wrong).status
            XCTAssertEqual(refused, 400)
        }
        for preset in ["app", "admin"] {
            let refused = try await call("POST", "/admin/api/tokens", signed: ada, json: ["name": preset, "preset": preset])
            XCTAssertEqual(refused.status, 403, preset)
        }
        // At `review`: the app too, never admin. Taken away, the token
        // it made only reads.
        _ = try await call("POST", "/admin/api/accounts/\(id)", signed: max, json: ["level": "review"])
        let mac = try await call("POST", "/admin/api/tokens", signed: ada, json: ["name": "mac", "preset": "app"])
        let secret = try XCTUnwrap(mac.body?["secret"]?.stringValue)
        let admin = try await call("POST", "/admin/api/tokens", signed: ada, json: ["name": "x", "preset": "admin"]).status
        XCTAssertEqual(admin, 403)
        let whole = try await call("GET", "/admin/api/tokens", signed: ada)
        XCTAssertEqual(whole.body?["tokens"]?.arrayValue?.count, 1)
        XCTAssertNil(whole.body?["tokens"]?.arrayValue?.first?["withheld"])
        _ = try await call("POST", "/admin/api/accounts/\(id)", signed: max, json: ["level": "read"])
        let read = try await call("GET", "/cas/v1/hello", bearer: secret).status
        XCTAssertEqual(read, 200)
        let shown = try await call("GET", "/admin/api/tokens", signed: ada)
        XCTAssertEqual(shown.body?["tokens"]?.arrayValue?.first?["withheld"], ["cas.write", "ghidra.use"])

        _ = try await call("POST", "/admin/api/accounts/\(id)", signed: max, json: ["disabled": true])
        let out = try await call("GET", "/admin/api/session", signed: ada).status
        XCTAssertEqual(out, 401)
        let dead = try await call("GET", "/cas/v1/hello", bearer: secret).status
        XCTAssertEqual(dead, 401)
    }

    /// Every route listed here against every role. A new route needs its line:
    /// nothing notices one that is missing.
    func testEachRoleOpensItsRoutesAndNoOther() async throws {
        let max = try await signIn()
        func account(_ login: String, _ role: String) async throws -> Signed {
            let made = try await call("POST", "/admin/api/accounts", signed: max, json: ["login": login, "role": role])
            let temporary = try XCTUnwrap(made.body?["password"]?.stringValue)
            let first = try await signIn(login, temporary)
            return try signed(by: try await call("POST", "/admin/api/password", signed: first,
                                                 json: ["old": temporary, "new": Self.password]).response)
        }
        let observer = try await account("olga", "observer")
        let user = try await account("ada", "user")
        let tokens = try await call("GET", "/admin/api/tokens?all=1", signed: max)
        let foreign = try XCTUnwrap(tokens.body?["tokens"]?.arrayValue?.first?["id"]?.stringValue)

        // 1: admin alone; 2: the observer too; 3: everybody.
        let routes: [(String, String, Int)] = [
            ("GET", "session", 3), ("GET", "tokens", 3), ("GET", "tokens?all=1", 1),
            ("POST", "tokens/\(foreign)/account", 1),
            ("GET", "accounts", 1), ("POST", "accounts", 1), ("POST", "accounts/x", 1), ("POST", "accounts/x/password", 1),
            ("GET", "documents", 2), ("GET", "activity", 2), ("GET", "events", 2), ("GET", "configuration", 1),
            ("GET", "status", 2), ("GET", "type-proposals", 2), ("GET", "issues", 3), ("GET", "tickets", 3),
            ("POST", "leases/x/close", 1), ("POST", "modules/x/forget", 1), ("POST", "issues/x/resolve", 1), ("POST", "issues/x/status", 1),
            ("POST", "tickets/x/force", 1), ("DELETE", "tickets/x", 1), ("POST", "type-proposals/x/decide", 1),
            ("POST", "uploads?name=x", 1), ("POST", "documents/x/describe", 1), ("DELETE", "documents/x", 1),
            ("PUT", "documents/order", 1),
            // The catalogue: every role reads it; describing and linking is
            // the right `catalog`'s, an administrator's.
            ("POST", "catalog", 3), ("GET", "catalog/book", 2), ("GET", "catalog/firmware/x/differences", 2),
            ("GET", "catalog/summary/x", 3),
            ("POST", "catalog/describe", 1), ("POST", "catalog/edit", 1), ("POST", "catalog/link", 1)
        ]
        for (method, path, level) in routes {
            for (who, signed, rank) in [("admin", max, 1), ("observer", observer, 2), ("user", user, 3)] {
                let status = try await call(method, "/admin/api/\(path)", signed: signed).status
                if rank <= level {
                    XCTAssertNotEqual(status, 403, "\(who) \(method) \(path)")
                } else {
                    XCTAssertEqual(status, 403, "\(who) \(method) \(path)")
                }
            }
            let byApp = try await call(method, "/admin/api/\(path)", bearer: app).status
            XCTAssertEqual(byApp, path == "session" ? 200 : 403, "an app's token, \(method) \(path)")
        }
        // Another's token is not there for who may not see it.
        for signed in [observer, user] {
            for verb in ["rotate", "revoke"] {
                let status = try await call("POST", "/admin/api/tokens/\(foreign)/\(verb)", signed: signed).status
                XCTAssertEqual(status, 404)
            }
        }
        let byToken = try await call("POST", "/admin/api/password", bearer: admin, json: ["old": "a", "new": "b"]).status
        XCTAssertEqual(byToken, 403)
    }

    /// What was in other people's calls, where they connect from and where the
    /// server keeps its files are not in an observer's answers (§9), and are in
    /// an administrator's.
    func testAnObserverIsNotGivenWorkAddressesOrPaths() throws {
        // The row as the server makes it, so its names cannot drift from these.
        let agents = ServerActivity()
        agents.opened(number: 1, about: "test")
        let started = Date()
        agents.finished(AgentCallRecord(id: UUID(), client: "x", tool: "ghidra_rename", arguments: ["name": "SecretName"],
                                        started: started, duration: .milliseconds(12), finished: started,
                                        answerBytes: 5, outcome: .toolError("SecretName is taken")), connection: 1)
        let row = Console.agent(try XCTUnwrap(agents.listed.first))
        XCTAssertTrue(String(decoding: row.encoded(), as: UTF8.self).contains("SecretName is taken"), "an administrator's")
        let request: JSONValue = ["id": "2", "method": "GET", "status": 200, "peer": "192.0.2.7:5000",
                                  "path": "/ghidra/v1/live/ab/function/SecretName?name=SecretName"]
        let activity = ConsoleObserver.activity([
            "mcp": [row],
            "rest": [["name": "studio", "last": "GET /ghidra/v1/live/ab/functions?search=SecretName", "log": [request]]],
            "leases": [["module": "ab", "holder": "studio"]]
        ])
        let said = String(decoding: activity.encoded(), as: UTF8.self)
        for hidden in ["SecretName", "192.0.2.7"] { XCTAssertFalse(said.contains(hidden), said) }
        let shown = activity["mcp"]?.arrayValue?.first?["log"]?.arrayValue?.first
        XCTAssertEqual(shown?["tool"], "ghidra_rename")
        XCTAssertNotNil(shown?["outcome"])
        XCTAssertNotNil(shown?["duration_ms"])
        XCTAssertEqual(activity["rest"]?.arrayValue?.first?["last"], "GET /ghidra/v1/live/ab/functions")
        XCTAssertEqual(activity["rest"]?.arrayValue?.first?["log"]?.arrayValue?.first?["path"], "/ghidra/v1/live/ab/function/:at")
        XCTAssertEqual(activity["leases"]?.arrayValue?.first?["holder"], "studio")
        XCTAssertEqual(ConsoleObserver.route("/ghidra/v1/live/ab/write/function/extend"), "/ghidra/v1/live/ab/write/function/extend")
        XCTAssertEqual(ConsoleObserver.route("/cas/v1/refs/projects/SecretName"), "/cas/v1/refs/:name/:name")

        let events = try JSONValue.parse(ConsoleObserver.events(Data(#"""
            {"events":[{"seq":1,"kind":"publish_refused","name":"M","reason":"SecretName"},
            {"seq":2,"kind":"a_later_kind","reason":"SecretName"},{"seq":3,"kind":"lease_release","reason":"discarded"},
            {"seq":4,"kind":"entrance_switch","reason":"closed"}],"last":4}
            """#.utf8)))
        XCTAssertEqual(events["events"]?.arrayValue?.map { $0["reason"] }, [nil, nil, "discarded", "closed"])
        XCTAssertEqual(events["events"]?.arrayValue?.first?["name"], "M")
        XCTAssertEqual(events["last"], 4)

        let status = ConsoleObserver.status(["version": "1", "store": "/data/store", "socket": "/data/s", "tokens_file": "/data/t",
                                             "ghidra": "12.1.2 at /opt/ghidra", "sessions": 2])
        XCTAssertEqual(status, ["version": "1", "ghidra": "12.1.2", "sessions": 2])
        XCTAssertEqual(ConsoleObserver.status(["ghidra": "no Ghidra in /opt"])["ghidra"], "see the server's log")
    }

    /// The same through the routes: a known argument, address and path is
    /// searched for in every answer an observer may ask for.
    func testAnObserversAnswersHoldNoPathOrAddress() async throws {
        let max = try await signIn()
        let made = try await call("POST", "/admin/api/accounts", signed: max, json: ["login": "olga", "role": "observer"])
        let temporary = try XCTUnwrap(made.body?["password"]?.stringValue)
        let first = try await signIn("olga", temporary)
        let olga = try signed(by: try await call("POST", "/admin/api/password", signed: first,
                                                 json: ["old": temporary, "new": Self.password]).response)
        _ = try await call("GET", "/cas/v1/hello?sought=SecretName", bearer: app)
        for page in ["activity", "events", "status", "documents", "issues", "tickets"] {
            let body = try await call("GET", "/admin/api/\(page)", signed: olga).body
            let said = body.map { String(decoding: $0.encoded(), as: UTF8.self) } ?? ""
            for hidden in ["SecretName", #""peer""#, #""tokens_file""#, #""socket""#, #""store""#, "127.0.0.1:"] {
                if page == "status", hidden == "127.0.0.1:" { continue }  // The address it listens on.
                XCTAssertFalse(said.contains(hidden), "\(page): \(hidden)")
            }
        }
        let whole = try await call("GET", "/admin/api/status", signed: max).body
        XCTAssertNotNil(whole?["store"])
        XCTAssertNotNil(whole?["tokens_file"])
    }

    /// The numbers of each token beside the account's; a revoked one keeps its own.
    func testWhatEachTokenUsed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try ServerSchema.open(in: folder), authorizer = try ServerAuthorizer(database: database)
        let ada = try authorizer.accounts.add(login: "ada", name: "", role: .user, level: .read, temporaryPassword: "correct horse")
        let book = EntranceBook(database: database)
        let made = try ["mac", "bench"].map { try authorizer.tokens.add(name: $0, rights: [.casRead], account: ada).token }
        for (token, bytes) in zip(made, [10, 32]) { book.count(ada.id, token: token.id) { $0.bytes += bytes } }
        try authorizer.tokens.revoke(made[1].id)
        let usage = try Console.usage(of: ada.id, in: book, tokens: authorizer.tokens)
        XCTAssertEqual(usage["today"]?["bytes"], 42)
        let rows = Dictionary(uniqueKeysWithValues: (usage["tokens"]?.arrayValue ?? []).map { ($0["name"]?.stringValue ?? "?", $0) })
        XCTAssertEqual(rows["ada/mac"]?["today"]?["bytes"], 10)
        XCTAssertEqual(rows["ada/bench"]?["today"]?["bytes"], 32)
        XCTAssertEqual([rows["ada/mac"]?["revoked"], rows["ada/bench"]?["revoked"]], [false, true])
        XCTAssertEqual(try Console.usage(of: "another", in: book, tokens: authorizer.tokens)["tokens"], [])
    }

    /// What the server may use: everybody of the console sees it,
    /// `console.manage` changes it, at once and over a restart, and the
    /// activity says who did.
    func testTheServersResourcesAreChangedByAnAdministrator() async throws {
        let max = try await signIn()
        func signed(_ login: String, _ role: String) async throws -> Signed {
            let made = try await call("POST", "/admin/api/accounts", signed: max, json: ["login": login, "role": role])
            let temporary = try XCTUnwrap(made.body?["password"]?.stringValue)
            let first = try await signIn(login, temporary)
            return try self.signed(by: try await call("POST", "/admin/api/password", signed: first,
                                                      json: ["old": temporary, "new": Self.password]).response)
        }
        let olga = try await signed("olga", "observer"), ada = try await signed("ada", "user")
        func set(_ values: Any, _ who: Signed) async throws -> Int {
            try await call("POST", "/admin/api/resources", signed: who, json: ["values": values]).status
        }
        for who in [olga, ada] {
            let status = try await set(["processes": 6], who)
            XCTAssertEqual(status, 403)
        }
        let unguarded = try await call("POST", "/admin/api/resources", signed: max, csrf: false, json: ["values": ["processes": 6]])
        XCTAssertEqual(unguarded.status, 403)
        let wrong: [Any] = [["processes": 0], ["processes": 17], ["processes": "many"], ["processes": 1.5], ["memory": 5],
                            [String: Int](), ["processes": 6, "idle": 1]]
        for values in wrong {
            let status = try await set(values, max)
            XCTAssertEqual(status, 400, "\(values)")
        }
        func values() async throws -> JSONValue? {
            try await call("GET", "/admin/api/status", signed: olga).body?["resources"]?["values"]
        }
        var now = try await values()
        XCTAssertEqual(now?["processes"]?["value"], 4, "a refused change changes nothing")

        let big = Data(repeating: 7, count: (1 << 20) + 1)
        let taken = try await set(["processes": 6, "upload_bytes": 1 << 20, "documents": 3], max)
        XCTAssertEqual(taken, 200)
        now = try await values()
        XCTAssertEqual(now?["processes"], ["value": 6, "standard": 4, "own": true, "least": 1, "most": 16])
        XCTAssertEqual(server.documents?.limits.documents, 3)
        let refused = try await call("POST", "/admin/api/uploads?name=big.bin", signed: max, body: big)
        XCTAssertEqual(refused.status, 413)

        let database = try ServerSchema.open(in: directory)
        XCTAssertEqual(ResourceBook(database: database)[.processes], 6, "kept for the next start")
        let back = try await set(["processes": NSNull(), "upload_bytes": NSNull()], max)
        XCTAssertEqual(back, 200)
        let upload = try await call("POST", "/admin/api/uploads?name=big.bin", signed: max, body: big)
        XCTAssertEqual(upload.status, 200, "\(String(describing: upload.body))")
        let events = try await call("GET", "/admin/api/events", signed: olga).body?["events"]?.arrayValue?
            .filter { $0["kind"] == "resources" } ?? []
        XCTAssertEqual(events.compactMap { $0["reason"]?.stringValue }.sorted(),
                       ["documents 8 → 3, processes 4 → 6, upload_bytes 268435456 → 1048576",
                        "processes 6 → 4 (the standard), upload_bytes 1048576 → 268435456 (the standard)"])
        XCTAssertNotNil(events.first?["by"]?.stringValue)
    }

    /// What accounts use at the public entrance, and its limits: everybody of
    /// the console reads them, `console.manage` changes them, and the activity
    /// says who did.
    func testTheEntrancesLimitsAreChangedByAnAdministrator() async throws {
        let max = try await signIn()
        func person(_ login: String, _ role: String) async throws -> (id: String, signed: Signed) {
            let made = try await call("POST", "/admin/api/accounts", signed: max, json: ["login": login, "role": role])
            let temporary = try XCTUnwrap(made.body?["password"]?.stringValue)
            let first = try await signIn(login, temporary)
            return (try XCTUnwrap(made.body?["account"]?["id"]?.stringValue),
                    try signed(by: try await call("POST", "/admin/api/password", signed: first,
                                                  json: ["old": temporary, "new": Self.password]).response))
        }
        let olga = try await person("olga", "observer"), ada = try await person("ada", "user")
        func set(_ json: [String: Any], _ signed: Signed? = nil) async throws -> Int {
            try await call("POST", "/admin/api/entrance/limits", signed: signed ?? max, json: json).status
        }
        let mine: [String: Any] = ["account": ada.id, "limits": ["bytes": 1_073_741_824, "reports": 40]]
        let refused = [try await set(mine, olga.signed), try await set(mine, ada.signed),
                       try await call("GET", "/admin/api/entrance", signed: ada.signed).status]
        XCTAssertEqual(refused, [403, 403, 403])
        let wrong: [[String: Any]] = [["limits": ["bytes": 0]], ["limits": ["bytes": "many"]], ["limits": ["memory": 5]], ["limits": [String: Int]()],
                                  ["account": ada.id, "limits": ["reports": 40, "requests": 1_000_000]]]
        for json in wrong {
            let status = try await set(json)
            XCTAssertEqual(status, 400, "\(json)")
        }
        let nobody = try await set(["account": "everybody", "limits": ["reports": 40]])
        XCTAssertEqual(nobody, 404)
        let taken = [try await set(mine), try await set(["limits": ["requests": 600]])]
        XCTAssertEqual(taken, [200, 200])
        let page = try await call("GET", "/admin/api/entrance", signed: olga.signed).body
        XCTAssertEqual([page?["open"], page?["configured"]], [false, false])
        var switched: [Int] = []
        for who in [max, olga.signed, ada.signed] {
            switched.append(try await call("POST", "/admin/api/entrance/switch", signed: who, json: ["open": true]).status)
        }
        XCTAssertEqual(switched, [404, 403, 403], "no socket is named here: nothing to open")
        XCTAssertEqual(page?["limits"]?["requests"]?["value"], 600)
        let row = page?["accounts"]?.arrayValue?.first { $0["login"] == "ada" }
        XCTAssertEqual(row?["limits"]?["bytes"], ["value": 1_073_741_824, "own": true])
        XCTAssertEqual(row?["limits"]?["requests"], ["value": 600, "own": false])
        let back = try await set(["account": ada.id, "limits": ["bytes": NSNull()]])
        XCTAssertEqual(back, 200)
        let events = try await call("GET", "/admin/api/events", signed: olga.signed).body?["events"]?.arrayValue?
            .filter { $0["kind"] == "entrance_limit" } ?? []
        XCTAssertEqual(events.map { $0["name"] }, ["ada", "everybody", "ada"])
        XCTAssertEqual(events.first?["reason"], "bytes 524288000 → 1073741824, reports 20 → 40")
        XCTAssertEqual(events.last?["reason"], "bytes 1073741824 → 524288000 (everybody's)")
        XCTAssertNotNil(events.first?["by"]?.stringValue)
    }

    /// A REST client is a row per token; the console's own reads are not.
    /// The status names what the server holds.
    func testActivityAndStatus() async throws {
        let signed = try await signIn()
        _ = try await call("GET", "/cas/v1/hello", bearer: app)
        _ = try await call("PUT", "/cas/v1/objects/00", bearer: reader, body: Data("x".utf8))
        _ = try await call("GET", "/cas/v1/hello", bearer: "stranger")
        let activity = try await call("GET", "/admin/api/activity", signed: signed)
        let rest = activity.body?["rest"]?.arrayValue ?? []
        XCTAssertEqual(Set(rest.compactMap { $0["name"]?.stringValue }), ["studio", "reader", RESTActivity.anonymous])
        let refused = rest.first { $0["name"]?.stringValue == "reader" }
        XCTAssertEqual(refused?["refused"], .count(1))
        XCTAssertEqual(refused?["last_status"], .count(403))
        let studio = rest.first { $0["name"]?.stringValue == "studio" }
        let log = studio?["log"]?.arrayValue ?? []
        XCTAssertEqual(log.count, 1, "the token's log carries the request itself")
        XCTAssertEqual(log.first?["method"]?.stringValue, "GET")
        XCTAssertEqual(log.first?["path"]?.stringValue, "/cas/v1/hello")
        XCTAssertEqual(log.first?["status"], .count(200))
        XCTAssertEqual(log.first?["running"], .bool(false))
        XCTAssertEqual(activity.body?["mcp"], .array([]))
        XCTAssertEqual(activity.body?["leases"], .null, "no Ghidra role, no modules in work to show")
        XCTAssertNil(activity.body?["agent"], "how to connect is the Configuration page's")

        // The Configuration page: each client of the app's Settings, in its form.
        let configuration = try await call("GET", "/admin/api/configuration", signed: signed)
        let agent = configuration.body?["agent"]
        XCTAssertTrue(agent?["socket"]?.stringValue?.hasSuffix(".sock") == true)
        XCTAssertEqual(agent?["server_name"]?.stringValue, "byteripper-server")
        let clients = agent?["clients"]?.arrayValue ?? []
        XCTAssertEqual(clients.compactMap { $0["id"]?.stringValue }, ["claude-code", "claude-desktop", "cursor", "other"])
        XCTAssertEqual(clients.compactMap { $0["form"]?.stringValue }, ["shell", "json", "json", "fields"])
        XCTAssertTrue(clients[0]["text"]?.stringValue?.hasPrefix("claude mcp add --scope user byteripper-server -- ") == true)
        XCTAssertTrue(clients[1]["text"]?.stringValue?.contains("\"mcpServers\"") == true)
        XCTAssertEqual(clients[3]["fields"]?.arrayValue?.compactMap { $0["name"]?.stringValue },
                       ["Name", "Transport", "Command", "Arguments", "Environment"])

        let status = try await call("GET", "/admin/api/status", signed: signed)
        XCTAssertEqual(status.body?["version"]?.stringValue, Server.version)
        XCTAssertEqual(status.body?["roles"], ["cas"])
        XCTAssertNil(status.body?["ghidra"], "Ghidra is not a role here")
        XCTAssertNil(status.body?["type_archives"], "no modules are opened here")
        XCTAssertEqual(status.body?["sessions"], .count(1))
        XCTAssertEqual(status.body?["addresses"]?.arrayValue?.count, 1)
        XCTAssertNotNil(status.body?["memory"])
    }

    /// The server log on the Activity page: this run's start, read on from a
    /// number; a start whose run before it never stopped says so, and a stop
    /// is written down.
    func testTheServerLogSaysStartsStopsAndACrash() async throws {
        let signed = try await signIn()
        let refused = try await call("GET", "/admin/api/events")
        XCTAssertEqual(refused.status, 401, "the log is behind the session")
        let first = try await call("GET", "/admin/api/events", signed: signed)
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(first.body?["last"], .count(1))
        let started = first.body?["events"]?.arrayValue ?? []
        XCTAssertEqual(started.compactMap { $0["kind"]?.stringValue }, ["server_start"])
        XCTAssertEqual(started.first?["pid"], .count(Int(getpid())))
        XCTAssertNil(started.first?["unclean"], "the first run has nothing before it")

        // A whole copy of the database stands beside it, made after the start.
        let copy = directory.appendingPathComponent("server-backup.db")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: copy.path) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let copied = try Database(url: copy, steps: ServerSchema.steps)
        XCTAssertEqual(try ActivityLog(database: copied).events().map(\.kind), ["server_start"])

        // A second server on the same store while this one never stopped: as
        // after a crash, its start says the run before ended without a stop.
        var configuration = server.configuration
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        let second = Server(configuration: configuration, log: { _ in })
        try await second.start()
        second.stop()
        // Read from the database, as the next start reads them.
        let kept = try ActivityLog(database: ServerSchema.open(in: directory)).events()
        XCTAssertEqual(kept.map(\.kind), ["server_start", "server_start", "server_stop"])
        XCTAssertEqual(kept.map(\.seq), [1, 2, 3])
        XCTAssertEqual(kept[1].unclean, true)
        XCTAssertNil(kept[2].unclean)
        let after = try await call("GET", "/admin/api/events?after=2", signed: signed)
        XCTAssertEqual((after.body?["events"]?.arrayValue ?? []).compactMap { $0["kind"]?.stringValue }, ["server_stop"],
                       "read on from a number")
    }

    /// The version a start writes down is the install's, from `VERSION`
    /// beside the binary's folder; a checkout's build has none.
    func testTheVersionComesFromTheInstallsVersionFile() async throws {
        let install = directory.appendingPathComponent("install")
        try FileManager.default.createDirectory(at: install.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try "version: v0.10-686-g746207a7\ncommit: 746207a7\nbranch: main\n"
            .write(to: install.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        let build = Server.build(executable: install.appendingPathComponent("bin/byteripper-server").path)
        XCTAssertEqual(build.version, "v0.10-686-g746207a7")
        XCTAssertEqual(build.commit, "746207a7")
        let none = Server.build(executable: directory.appendingPathComponent("elsewhere/bin/x").path)
        XCTAssertNil(none.version)
    }

    /// The shell words the console prints survive a path with a space — the
    /// server's own folder has one on every Mac.
    func testTheAgentConfigurationQuotesItsPaths() async {
        let agent = ConsoleAgent(
            socket: "/Users/a b/Library/Application Support/ByteRipper/Server/mcp.sock",
            binary: "/Users/a b/Tools/byteripper-server")
        XCTAssertEqual(agent.command,
                       "'/Users/a b/Tools/byteripper-server' relay --mcp-socket "
                       + "'/Users/a b/Library/Application Support/ByteRipper/Server/mcp.sock'")
        XCTAssertTrue(agent.text(for: .claudeCode).hasPrefix("claude mcp add --scope user byteripper-server -- '"))
        XCTAssertTrue(agent.text(for: .claudeDesktop).contains("\"command\": \"/Users/a b/Tools/byteripper-server\""))
        XCTAssertEqual(agent.text(for: .cursor), agent.text(for: .claudeDesktop), "the two read the same block")
        XCTAssertTrue(agent.text(for: .other).contains("Transport    stdio"), agent.text(for: .other))
        XCTAssertEqual(ConsoleAgent.quoted("/opt/homebrew/bin/byteripper-server"),
                       "/opt/homebrew/bin/byteripper-server", "a plain path is left alone")
    }

    /// The activity rows carry the request itself, not only a count: a call is
    /// listed while it runs, and the answer takes the running line's place.
    func testActivityKeepsTheRequestsOfACall() async throws {
        let activity = RESTActivity()
        let principal = HTTPPrincipal(id: "t-1", name: "studio", rights: [.casRead])
        let id = UUID()
        let started = Date()
        activity.record(HTTPActivity(id: id, method: "POST", path: "/cas/v1/objects", phase: .started,
                                     started: started, principal: principal, peer: "127.0.0.1:5000"))
        var row = try XCTUnwrap(activity.listed.first)
        XCTAssertEqual(row.requests, 0, "a running request is not counted yet")
        XCTAssertEqual(row.log.count, 1)
        XCTAssertTrue(row.log[0].isRunning)
        XCTAssertEqual(row.log[0].peer, "127.0.0.1:5000")

        activity.record(HTTPActivity(id: id, method: "POST", path: "/cas/v1/objects", phase: .finished,
                                     started: started, status: .ok, duration: 0.25,
                                     principal: principal, peer: "127.0.0.1:5000"))
        row = try XCTUnwrap(activity.listed.first)
        XCTAssertEqual(row.requests, 1)
        XCTAssertEqual(row.log.count, 1, "the answer replaces the running line")
        XCTAssertEqual(row.log[0].status, 200)
        XCTAssertEqual(row.log[0].duration, 0.25, accuracy: 0.001)
        XCTAssertFalse(row.log[0].isRunning)
    }

    /// A connection that has called no tool is not listed: a Claude Code
    /// session connects at start whether or not it ever uses the server.
    func testAnAgentShowsFromItsFirstCall() async throws {
        let activity = ServerActivity()
        activity.opened(number: 1, about: "test")
        activity.spoke(1)
        XCTAssertTrue(activity.listed.isEmpty, "connected and listed the tools, called none")
        let started = Date()
        activity.started(AgentCallRecord(id: UUID(), client: "x", tool: "documents", arguments: [:],
                                         started: started, duration: .zero, finished: started,
                                         answerBytes: 0, outcome: .running), connection: 1)
        XCTAssertEqual(activity.listed.map(\.number), [1], "listed while its first call runs")
    }

    /// The same for an agent connection: its log shows the tool while it works
    /// and what came of it when it ends.
    func testAnAgentsCallLogShowsTheRunningCall() async throws {
        let activity = ServerActivity()
        activity.opened(number: 1, about: "test")
        let id = UUID()
        let started = Date()
        let running = AgentCallRecord(id: id, client: "x", tool: "uefi_find", arguments: ["name": "PE32 image"],
                                      started: started, duration: .zero, finished: started,
                                      answerBytes: 0, outcome: .running)
        activity.started(running, connection: 1)
        var row = try XCTUnwrap(activity.listed.first)
        XCTAssertTrue(row.isWorking, "a call in flight is what the lamp blinks for")
        XCTAssertTrue(row.isActive())
        XCTAssertEqual(row.log[0].arguments, #"{"name":"PE32 image"}"#, "the question shows while it runs")
        XCTAssertEqual(row.log.map(\.tool), ["uefi_find"])
        XCTAssertTrue(row.log[0].isRunning)

        let ended = Date()
        let finished = AgentCallRecord(id: id, client: "x", tool: "uefi_find", arguments: ["name": "PE32 image"],
                                       started: started, duration: .milliseconds(120), finished: ended,
                                       answerBytes: 42, outcome: .answered)
        activity.finished(finished, connection: 1)
        row = try XCTUnwrap(activity.listed.first)
        XCTAssertFalse(row.isWorking)
        XCTAssertEqual(row.calls, 1)
        XCTAssertEqual(row.log.count, 1, "the answer replaces the running line")
        XCTAssertEqual(row.log[0].outcome, "answered")
        XCTAssertEqual(row.log[0].duration, 0.12, accuracy: 0.001)
        XCTAssertEqual(row.log[0].answerBytes, 42)
        // The lamp holds a moment after the call, as the app's dot does, and
        // then goes out.
        XCTAssertTrue(row.isActive(at: ended.addingTimeInterval(1)))
        XCTAssertFalse(row.isActive(at: ended.addingTimeInterval(ServerActivity.activityHold + 0.5)))
        activity.closed(1)
        XCTAssertTrue(activity.listed.isEmpty, "a closed connection takes its row with it")

        let long = JSONValue.string(String(repeating: "x", count: 5000))
        let cut = ServerActivity.arguments(["hex": long])
        XCTAssertEqual(cut.count, ServerActivity.argumentsLimit + 1, "cut, with an ellipsis")
        XCTAssertTrue(cut.hasSuffix("…"))
    }

    /// Every agent on the socket holds a lease as the one local holder, so
    /// the console says which connection took a module and which last named
    /// it, and the agent behind a connection by its Claude Code session name.
    func testALeaseSaysWhichConnectionWorksOnTheModule() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ServerActivity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/sessions"), withIntermediateDirectories: true)
        try Data(#"{"pid": 4242, "name": "Analyzis"}"#.utf8).write(to: home.appendingPathComponent(".claude/sessions/4242.json"))
        try Data(#"{"pid": 7, "name": "Someone else"}"#.utf8).write(to: home.appendingPathComponent(".claude/sessions/4243.json"))
        XCTAssertEqual(ServerActivity.agentName(clientPID: 4242, home: home), "Analyzis")
        XCTAssertNil(ServerActivity.agentName(clientPID: 4243, home: home), "a file of another process names nobody")
        XCTAssertNil(ServerActivity.agentName(clientPID: 4244, home: home), "a client that is not Claude Code has no session name")

        let activity = ServerActivity()
        activity.opened(number: 1, about: "claude, PID 4242", clientPID: 4242)
        activity.opened(number: 2, about: "claude, PID 4245", clientPID: 4245)
        let module = String(repeating: "ab", count: 32)
        func answer(_ tool: String, on connection: Int, _ outcome: AgentCallRecord.Outcome = .answered) {
            let now = Date()
            activity.finished(AgentCallRecord(client: "claude-code", tool: tool, arguments: ["module": .string(module.uppercased())],
                                              started: now, duration: .zero, finished: now, answerBytes: 2, outcome: outcome),
                              connection: connection)
        }
        answer("ghidra_take", on: 1)
        answer("ghidra_comment", on: 2)
        answer("ghidra_take", on: 2, .toolError("in work"))
        XCTAssertEqual(activity.takes[module]?.connection, 1, "a refused take takes nothing")
        XCTAssertEqual(activity.lastUses[module]?.connection, 2)
        XCTAssertEqual(activity.lastUses[module]?.tool, "ghidra_comment", "only an answered call counts")

        activity.closed(1)
        let taken = Console.use(try XCTUnwrap(activity.takes[module]), among: activity.listed)
        XCTAssertEqual(taken["number"], .count(1))
        XCTAssertEqual(taken["open"], .bool(false), "the connection that took it is gone; the take is still said")
        let last = Console.use(try XCTUnwrap(activity.lastUses[module]), among: activity.listed)
        XCTAssertEqual(last["open"], .bool(true))
        XCTAssertEqual(last["client"]?.stringValue, "claude, PID 4245")
    }

    /// A burst of failed attempts is spaced by the pause, not let through
    /// together after one: each waiter looks at the gate again when it wakes,
    /// in the turn that runs its attempt.
    func testABurstOfFailedSignInsIsSpaced() async throws {
        let gate = SignInGate(pause: 0.15)
        let started = Date()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    do {
                        _ = try await gate.attempt { () throws -> Int in throw HTTPError(.unauthorized, "no") }
                    } catch {}
                }
            }
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.42,
                                    "three attempts, each a pause behind the one before")
    }

    /// A failed sign-in is answered after the pause, and the next attempt
    /// waits it out.
    func testFailedSignInsAreSlowed() async throws {
        let gate = SignInGate(pause: 0.2)
        let started = Date()
        for _ in 0..<2 {
            do {
                _ = try await gate.attempt { () throws -> Int in throw HTTPError(.unauthorized, "no") }
            } catch {}
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.4)
        let value = try await gate.attempt { 7 }
        XCTAssertEqual(value, 7)
    }
}

/// The console's files are read on every request, so replacing them in the
/// install's bundle updates the console without restarting the server.
final class ConsoleAssetsFreshTests: XCTestCase {
    func testAFileReplacedOnDiskIsServedAsItIsNow() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConsoleAssetsFresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = HTTPResponse(.ok, headers: ["content-type": "text/javascript"], body: Data("old".utf8))
        let assets = ConsoleAssets(page: start, files: ["console.js": start], directory: directory)
        XCTAssertEqual(assets.current("console.js").body, Data("old".utf8), "nothing on disk: the start copy")
        try Data("new".utf8).write(to: directory.appendingPathComponent("console.js"))
        let now = assets.current("console.js")
        XCTAssertEqual(now.body, Data("new".utf8))
        XCTAssertEqual(now.headers["cache-control"], "no-cache")
        XCTAssertEqual(now.headers["content-type"], "text/javascript")
    }

    /// A module in work says which file it was taken from; one whose project
    /// does not say stays as it is.
    func testAModuleInWorkNamesItsFile() {
        let sources = [ConsoleModuleSource(module: "ab12", name: "CpuIo2Dxe", document: "dump.bin", holder: "token a")]
        let named = Console.withDocument(["module": "AB12", "holder": "token a"], from: sources)
        XCTAssertEqual(named["document"]?.stringValue, "dump.bin")
        XCTAssertEqual(named["holder"]?.stringValue, "token a")
        XCTAssertNil(Console.withDocument(["module": "cd34"], from: sources)["document"])
    }
}
