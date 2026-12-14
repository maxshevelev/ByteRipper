import AgentKit
import CodeAnalysis
import DumpHost
import Foundation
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
        var configuration = ServerConfiguration()
        configuration.roles = [.cas]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        configuration.dumpRoots = [dumps]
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

    private func signIn(_ secret: String? = nil) async throws -> Signed {
        let answer = try await call("POST", "/admin/login", json: ["token": secret ?? admin])
        XCTAssertEqual(answer.status, 200, "\(String(describing: answer.body))")
        let fields = answer.response.allHeaderFields as? [String: String] ?? [:]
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

    /// Only an admin token signs in; the session reads, and a change needs
    /// its CSRF token as well. The cookie opens nothing outside `/admin`.
    func testSignInAndCSRF() async throws {
        let wrong = try await call("POST", "/admin/login", json: ["token": "not-a-token"])
        XCTAssertEqual(wrong.status, 401)
        let notAdmin = try await call("POST", "/admin/login", json: ["token": app])
        XCTAssertEqual(notAdmin.status, 403)
        let form = try await call("POST", "/admin/login", body: Data("token=\(admin)".utf8),
                                  headers: ["Content-Type": "application/x-www-form-urlencoded"])
        XCTAssertEqual(form.status, 200, "a form's body signs in too")

        let signed = try await signIn()
        let session = try await call("GET", "/admin/api/session", signed: signed)
        XCTAssertEqual(session.body?["name"]?.stringValue, "admin")
        let unguarded = try await call("POST", "/admin/api/documents", signed: signed, csrf: false, json: ["path": "/x"])
        XCTAssertEqual(unguarded.status, 403, "a change without the CSRF token")
        let store = try await call("GET", "/cas/v1/hello", signed: signed)
        XCTAssertEqual(store.status, 401, "the console's cookie is no key to the store")

        let out = try await call("POST", "/admin/logout", signed: signed)
        XCTAssertEqual(out.status, 200)
        let status3 = try await call("GET", "/admin/api/session", signed: signed).status
        XCTAssertEqual(status3, 401)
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

    /// Open by path (and refused outside the roots), upload, reopen, the
    /// order, closing, deleting an upload — the registry's rules, through
    /// the routes.
    func testDocumentsThroughTheConsole() async throws {
        let signed = try await signIn()
        try SyntheticDump.image(marker: 1).write(to: dumps.appendingPathComponent("a.bin"))
        let opened = try await call("POST", "/admin/api/documents", signed: signed,
                                    json: ["path": dumps.appendingPathComponent("a.bin").path])
        XCTAssertEqual(opened.body?["id"]?.stringValue, "d1")
        let outside = try await call("POST", "/admin/api/documents", signed: signed, json: ["path": "/etc/hosts"])
        XCTAssertEqual(outside.status, 422)
        XCTAssertTrue(outside.body?["error"]?.stringValue?.contains("outside the dump roots") == true)
        // What the console itself refuses carries the console's headers too.
        XCTAssertEqual(outside.response.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNotNil(outside.response.value(forHTTPHeaderField: "Content-Security-Policy"))

        let uploaded = try await call("POST", "/admin/api/uploads?name=board%20one.bin", signed: signed,
                                      body: SyntheticDump.image(marker: 2))
        XCTAssertEqual(uploaded.body?["id"]?.stringValue, "d2")
        let unnamed = try await call("POST", "/admin/api/uploads", signed: signed, body: Data([1]))
        XCTAssertEqual(unnamed.status, 400)

        var list = try await call("GET", "/admin/api/documents", signed: signed)
        let rows = list.body?["documents"]?.arrayValue ?? []
        XCTAssertEqual(rows.map { $0["id"]?.stringValue }, ["d1", "d2"])
        XCTAssertEqual(rows[1]["name"]?.stringValue, "board one.bin")
        XCTAssertEqual(rows[1]["uploaded"], true)
        XCTAssertEqual(rows[0]["state"]?.stringValue, "open")
        XCTAssertEqual(list.body?["roots"]?.arrayValue?.first?["present"], true)
        XCTAssertEqual(list.body?["used"]?["documents"], .count(2))

        try SyntheticDump.image(marker: 9).write(to: dumps.appendingPathComponent("a.bin"))
        list = try await call("GET", "/admin/api/documents", signed: signed)
        XCTAssertEqual(list.body?["documents"]?.arrayValue?.first?["disk"]?.stringValue, "changed")
        let status4 = try await call("POST", "/admin/api/documents/d1/reopen", signed: signed).status
        XCTAssertEqual(status4, 200)
        list = try await call("GET", "/admin/api/documents", signed: signed)
        XCTAssertEqual(list.body?["documents"]?.arrayValue?.first?["version"], .count(2))

        let status5 = try await call("PUT", "/admin/api/documents/order", signed: signed, json: ["ids": ["d2", "d1"]]).status
        XCTAssertEqual(status5, 200)
        let status6 = try await call("DELETE", "/admin/api/documents/d1", signed: signed).status
        XCTAssertEqual(status6, 422,
                       "only an upload is deleted")
        let status7 = try await call("DELETE", "/admin/api/documents/d2", signed: signed).status
        XCTAssertEqual(status7, 200)
        let status8 = try await call("POST", "/admin/api/documents/d1/close", signed: signed).status
        XCTAssertEqual(status8, 200)
        list = try await call("GET", "/admin/api/documents", signed: signed)
        XCTAssertEqual(list.body?["documents"]?.arrayValue?.count, 0)
    }

    /// The file browser lists the roots, then the folders and files under
    /// one — folders first, hidden ones not at all — and never a folder
    /// outside them: not by `..`, not through a link. A link out is listed,
    /// marked, and refused. A file the registry holds carries its id.
    func testTheBrowserStaysInsideTheRoots() async throws {
        let signed = try await signIn()
        let real = { (url: URL) -> String in
            guard let pointer = realpath(url.path, nil) else { return url.path }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        let elsewhere = directory.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try SyntheticDump.image(marker: 5).write(to: elsewhere.appendingPathComponent("secret.bin"))
        let sub = dumps.appendingPathComponent("Lenovo", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try SyntheticDump.image(marker: 1).write(to: sub.appendingPathComponent("t480.bin"))
        try SyntheticDump.image(marker: 2).write(to: dumps.appendingPathComponent("b.bin"))
        try Data("x".utf8).write(to: dumps.appendingPathComponent(".DS_Store"))
        try FileManager.default.createSymbolicLink(at: dumps.appendingPathComponent("away"), withDestinationURL: elsewhere)
        try FileManager.default.createSymbolicLink(at: dumps.appendingPathComponent("away.bin"),
                                                   withDestinationURL: elsewhere.appendingPathComponent("secret.bin"))

        let top = try await call("GET", "/admin/api/browse", signed: signed)
        XCTAssertEqual(top.body?["entries"]?.arrayValue?.map { $0["kind"]?.stringValue }, ["root"])
        XCTAssertNil(top.body?["path"])

        let rootPath = real(dumps)
        func list(_ path: String) async throws -> (status: Int, body: JSONValue?) {
            let query = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
            let answer = try await call("GET", "/admin/api/browse?path=\(query)", signed: signed)
            return (answer.status, answer.body)
        }
        var folder = try await list(dumps.path)
        XCTAssertEqual(folder.body?["path"]?.stringValue, rootPath)
        XCTAssertEqual(folder.body?["root"]?.stringValue, rootPath)
        XCTAssertNil(folder.body?["parent"], "a root's way up is the top")
        let entries = folder.body?["entries"]?.arrayValue ?? []
        XCTAssertEqual(entries.map { $0["name"]?.stringValue }, ["away", "Lenovo", "away.bin", "b.bin"],
                       "folders first, by name; no hidden file")
        XCTAssertNotNil(entries[0]["unavailable"], "a link out of the roots is marked")
        XCTAssertNil(entries[1]["unavailable"])
        XCTAssertNotNil(entries[2]["unavailable"])
        XCTAssertEqual(entries[3]["size"], .count(0x1000))

        let opened = try await call("POST", "/admin/api/documents", signed: signed,
                                    json: ["path": entries[3]["path"]?.stringValue ?? ""])
        XCTAssertEqual(opened.status, 200)
        folder = try await list(dumps.path)
        let held = folder.body?["entries"]?.arrayValue?.first { $0["name"]?.stringValue == "b.bin" }
        XCTAssertEqual(held?["document"]?.stringValue, "d1")
        XCTAssertEqual(held?["state"]?.stringValue, "open")

        let inner = try await list(sub.path)
        XCTAssertEqual(inner.body?["parent"]?.stringValue, rootPath)
        XCTAssertEqual(inner.body?["entries"]?.arrayValue?.map { $0["name"]?.stringValue }, ["t480.bin"])

        for outside in [dumps.path + "/..", "/etc", dumps.appendingPathComponent("away").path,
                        dumps.appendingPathComponent("nothing").path] {
            let refused = try await list(outside)
            XCTAssertEqual(refused.status, 422, outside)
        }
    }

    /// A secret is answered once, at making or rotating, never listed; the
    /// last admin token cannot be revoked, and a revocation ends its sessions.
    func testTokensThroughTheConsole() async throws {
        let signed = try await signIn()
        let made = try await call("POST", "/admin/api/tokens", signed: signed, json: ["name": "bench", "preset": "app"])
        let secret = try XCTUnwrap(made.body?["secret"]?.stringValue)
        let id = try XCTUnwrap(made.body?["id"]?.stringValue)
        let listed = try await call("GET", "/admin/api/tokens", signed: signed)
        XCTAssertFalse(String(decoding: listed.body?.encoded() ?? Data(), as: UTF8.self).contains(secret),
                       "the list never carries a secret")
        let bench = listed.body?["tokens"]?.arrayValue?.first { $0["id"]?.stringValue == id }
        XCTAssertEqual(bench?["rights"], ["cas.read", "cas.write", "ghidra.use"])
        let mine = listed.body?["tokens"]?.arrayValue?.first { $0["yours"] == true }
        XCTAssertEqual(mine?["name"]?.stringValue, "admin")
        let twice = try await call("POST", "/admin/api/tokens", signed: signed, json: ["name": "bench", "preset": "reader"])
        XCTAssertEqual(twice.status, 409)

        let rotated = try await call("POST", "/admin/api/tokens/\(id)/rotate", signed: signed)
        XCTAssertNotEqual(rotated.body?["secret"]?.stringValue, secret)
        let status9 = try await call("GET", "/cas/v1/hello", bearer: secret).status
        XCTAssertEqual(status9, 401, "the old secret is refused")

        let adminID = try XCTUnwrap(mine?["id"]?.stringValue)
        let last = try await call("POST", "/admin/api/tokens/\(adminID)/revoke", signed: signed)
        XCTAssertEqual(last.status, 409, "the last admin token stays")

        let second = try await call("POST", "/admin/api/tokens", signed: signed, json: ["name": "ops", "preset": "admin"])
        let opsSecret = try XCTUnwrap(second.body?["secret"]?.stringValue)
        let opsSigned = try await signIn(opsSecret)
        let opsID = try XCTUnwrap(second.body?["id"]?.stringValue)
        let status10 = try await call("POST", "/admin/api/tokens/\(opsID)/revoke", signed: signed).status
        XCTAssertEqual(status10, 200)
        let status11 = try await call("GET", "/admin/api/session", signed: opsSigned).status
        XCTAssertEqual(status11, 401,
                       "a revoked token's sessions end")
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

        // A second server on the same store while this one never stopped: as
        // after a crash, its start says the run before ended without a stop.
        var configuration = server.configuration
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        let second = Server(configuration: configuration, log: { _ in })
        try await second.start()
        second.stop()
        // One server keeps a store; the second's lines are read from the file
        // the store keeps, as the next start reads them.
        let kept = ActivityLog(file: directory.appendingPathComponent("store/private/events.jsonl")).events()
        XCTAssertEqual(kept.map(\.kind), ["server_start", "server_start", "server_stop"])
        XCTAssertEqual(kept.map(\.seq), [1, 2, 3])
        XCTAssertEqual(kept[1].unclean, true)
        XCTAssertNil(kept[2].unclean)
        let after = try await call("GET", "/admin/api/events?after=1", signed: signed)
        XCTAssertEqual(after.body?["events"], .array([]), "read on from a number: nothing after it here")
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
}
