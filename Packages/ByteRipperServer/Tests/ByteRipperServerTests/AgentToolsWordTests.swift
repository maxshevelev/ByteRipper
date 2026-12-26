import CASService
import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerAuth
import XCTest
@testable import ByteRipperServer

/// What the server tells the app an agent may be given, by the account's level
/// (`Design/SERVER_ACCOUNTS.md` §8). In memory: the routes are asked directly,
/// with the principal the server's own authorizer makes.
final class AgentToolsWordTests: XCTestCase {
    private var directory: URL!
    private var authorizer: ServerAuthorizer!
    private var router: HTTPRouter!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentToolsWordTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        authorizer = try ServerAuthorizer(database: ServerSchema.open(in: directory))
        router = try CASService(store: ContentStore(root: directory.appendingPathComponent("store"))).routes()
    }

    override func tearDown() {
        authorizer = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func ask(_ router: HTTPRouter, _ method: String, _ path: String, _ secret: String,
                     query: [String: String] = [:], body: Data = Data()) async throws -> HTTPResponse {
        var request = HTTPRequest(method: method, path: path, query: query,
                                  headers: ["authorization": "Bearer \(secret)"], body: body, peer: "127.0.0.1:52000")
        request.principal = try authorizer.principal(for: request)
        return await router.handle(request)
    }

    private func words(_ secret: String) async throws -> [String?] {
        let hello = try await ask(router, "GET", "/cas/v1/hello", secret)
        let changes = try await ask(router, "GET", "/cas/v1/changes", secret, query: ["since": "0"])
        return [try JSONDecoder().decode(ServedStoreProtocol.Hello.self, from: hello.body).agentTools,
                try JSONDecoder().decode(ServedStoreProtocol.Changes.self, from: changes.body).agentTools]
    }

    private func account(_ login: String, _ level: AccessLevel, _ role: Role = .user) throws -> AccountStore.Account {
        try authorizer.accounts.add(login: login, name: "", role: role, level: level, temporaryPassword: "correct horse")
    }

    func testTheWordIsTheAccountsLevelAndFollowsIt() async throws {
        _ = try account("root", .review, .admin)
        let ada = try account("ada", .review)
        let secret = try authorizer.tokens.add(name: "mac", rights: TokenPreset.app.rights, account: ada).secret
        for (level, word) in [(AccessLevel.review, "review"), (.analyse, "reading"), (.read, "none"), (.analyse, "reading")] {
            _ = try authorizer.accounts.update(ada.id, level: level)
            let told = try await words(secret)
            XCTAssertEqual(told, [word, word], "\(level)")
        }
        // The level comes with these roles.
        let eve = try account("eve", .read, .observer)
        let observers = try await words(try authorizer.tokens.add(name: "eve", rights: [.casRead], account: eve).secret)
        XCTAssertEqual(observers, ["reading", "reading"])
    }

    /// At `review`, and for a token of nobody's, the rights decide.
    func testAReviewersTokenThatCannotWriteOnlyReads() async throws {
        let ada = try account("ada", .review)
        for (name, rights, word) in [("a", [HTTPRight.casRead], "reading"), ("b", [.casRead, .ghidraUse], "reading"),
                                     ("c", [.casRead, .casWrite, .ghidraUse], "review")] as [(String, Set<HTTPRight>, String)] {
            let hers = try await words(try authorizer.tokens.add(name: name, rights: rights, account: ada).secret)
            XCTAssertEqual(hers, [word, word], name)
            let nobodys = try await words(try authorizer.tokens.add(name: "n\(name)", rights: rights).secret)
            XCTAssertEqual(nobodys, [word, word], "nobody's \(name)")
        }
        let admins = try await words(try authorizer.tokens.add(name: "ops", rights: [.admin]).secret)
        XCTAssertEqual(admins, ["review", "review"])
    }

    /// What is listed at `reading` is answered: the reports, each account its own.
    func testAReadingAccountReportsAndSeesItsOwnAlone() async throws {
        let books = try ReviewBooks(database: ServerSchema.open(in: directory))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("GhidraProjects"),
                                                   ghidraHome: directory.appendingPathComponent("none"),
                                                   holder: "local", books: books),
                              writer: try ContentStore(root: directory.appendingPathComponent("store")))
        let routes = GhidraRoutes.routes(host: host, published: {})
        func token(_ login: String, _ level: AccessLevel) throws -> String {
            try authorizer.tokens.add(name: "mac-\(login)", rights: [.casRead], account: account(login, level)).secret
        }
        let ada = try token("ada", .analyse), bob = try token("bob", .analyse), eve = try token("eve", .read)
        let nobody = try authorizer.tokens.add(name: "script", rights: [.casRead]).secret
        let report = try JSONEncoder().encode(IssueBook.Report(tool: "code_query", answer: "x", expected: "y", module: nil))

        let sent = try await ask(routes, "POST", "/ghidra/v1/issues", ada, body: report)
        XCTAssertEqual(sent.status.code, 200, String(decoding: sent.body, as: UTF8.self))
        let id = try XCTUnwrap((try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])?["id"] as? String)
        let mine = String(decoding: try await ask(routes, "GET", "/ghidra/v1/issues/mine", ada).body, as: UTF8.self)
        XCTAssertTrue(mine.contains(id), mine)
        let bobs = try await ask(routes, "GET", "/ghidra/v1/issues/mine", bob)
        XCTAssertEqual(bobs.status.code, 200)
        XCTAssertFalse(String(decoding: bobs.body, as: UTF8.self).contains(id))
        let works = Data(#"{"works":true}"#.utf8)
        let strangers = try await ask(routes, "POST", "/ghidra/v1/issues/\(id)/confirm", bob, body: works)
        XCTAssertNotEqual(strangers.status.code, 200)

        for secret in [eve, nobody] {
            for (method, path, body) in [("POST", "issues", report), ("GET", "issues/mine", Data()),
                                         ("POST", "issues/\(id)/confirm", works)] {
                let refused = try await ask(routes, method, "/ghidra/v1/\(path)", secret, body: body)
                XCTAssertEqual(refused.status.code, 403, path)
            }
        }
        // Nothing else of Ghidra's opened with them.
        for path in ["issues", "modules", "kit"] {
            let refused = try await ask(routes, "GET", "/ghidra/v1/\(path)", ada)
            XCTAssertEqual(refused.status.code, 403, path)
        }
    }
}
