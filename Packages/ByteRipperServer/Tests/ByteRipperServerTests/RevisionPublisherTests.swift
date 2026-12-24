import AgentKit
import CASService
import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerAuth
import ServerMCP
import XCTest
@testable import ByteRipperServer

/// Whose agent published a revision is the token's to say, never the
/// caller's (`Design/TOOL_CONTRACTS.md` P17). In memory: the routes are asked
/// directly, with the principal the server's own authorizer makes. That a
/// publish of a project hands it on to its revision needs Ghidra, and is
/// tried with the jobs in `GhidraHostRepublishTests`.
final class RevisionPublisherTests: XCTestCase {
    private var directory: URL!
    private var authorizer: ServerAuthorizer!
    private let module = SHA256Digest(data: Data("module".utf8))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RevisionPublisherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        authorizer = try ServerAuthorizer(database: ServerSchema.open(in: directory))
        _ = try account("root", .admin)
    }

    override func tearDown() {
        authorizer = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func account(_ login: String, _ role: Role = .user) throws -> AccountStore.Account {
        try authorizer.accounts.add(login: login, name: "Person \(login)", role: role, level: .review,
                                    temporaryPassword: "correct horse")
    }

    /// The request as the server gets it from the network, its principal the authorizer's.
    private func request(_ method: String, _ path: String, secret: String?, query: [String: String] = [:],
                         headers: [String: String] = [:], body: Data = Data()) throws -> HTTPRequest {
        var headers = headers
        if let secret { headers["authorization"] = "Bearer \(secret)" }
        var request = HTTPRequest(method: method, path: path, query: query, headers: headers, body: body,
                                  peer: "127.0.0.1:52000")
        request.principal = secret == nil ? nil : try authorizer.principal(for: request)
        return request
    }

    // MARK: - The Ghidra routes

    func testARoutesPublisherIsTheTokensOwner() throws {
        let maxim = try account("maxim")
        _ = try account("zoe")
        let (_, secret) = try authorizer.tokens.add(name: "mac", rights: TokenPreset.app.rights, account: maxim)
        let named = try request("POST", "/ghidra/v1/modules/\(module.hex)/publish", secret: secret,
                                query: ["by": "person", "agent": "zoe", "publisher": "zoe", "login": "zoe"],
                                headers: ["x-login": "zoe"],
                                body: Data(#"{"publisher": {"account": "zoe"}, "by": "zoe", "agent": "zoe"}"#.utf8))
        XCTAssertEqual(GhidraRoutes.publisher(named), .agent(of: "maxim", token: ""))

        let (_, nobodys) = try authorizer.tokens.add(name: "studio", rights: TokenPreset.app.rights)
        XCTAssertEqual(GhidraRoutes.publisher(try request("POST", "/x", secret: nobodys, query: ["login": "zoe"])),
                       .agent(of: nil, token: "studio"))
        XCTAssertNil(GhidraRoutes.publisher(try request("POST", "/x", secret: nil)))
        XCTAssertThrowsError(try authorizer.principal(for: HTTPRequest(method: "POST", path: "/x", headers: [:])),
                             "a request without a token does not get as far as a route")
    }

    // MARK: - The MCP

    /// Lets nobody go on before all have come.
    private actor Meeting {
        private var missing: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(of count: Int) { missing = count }
        func arrive() async {
            missing -= 1
            guard missing > 0 else {
                waiting.forEach { $0.resume() }
                return
            }
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    /// A Ghidra whose publish answers whose it would be.
    private struct Publishing: GhidraBackendWithoutServer {
        var met: Meeting?
        func who() throws -> Data { try JSONEncoder().encode(["who": GhidraHost.publisher]) }
        func listModules() async throws -> Data { Data("{}".utf8) }
        func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data { Data("{}".utf8) }
        func openModule(_ module: SHA256Digest) async throws -> Data { Data("{}".utf8) }
        func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data { Data("{}".utf8) }
        func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data { Data("{}".utf8) }
        func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data { Data("{}".utf8) }
        func publishModule(_ module: SHA256Digest, by: String, options: GhidraHost.PublishOptions) async throws -> Data {
            await met?.arrive()
            return try who()
        }
        func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data { Data("{}".utf8) }
        func takeModule(_ module: SHA256Digest) async throws -> Data { Data("{}".utf8) }
        func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data { try who() }
        func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data { Data("{}".utf8) }
    }

    func testAnAgentsPublishIsTheTokensOwnersWhateverItSays() async throws {
        let server = AgentServer(info: AgentServerInfo(name: "byteripper-server", version: "1"),
                                 tools: GhidraTools.tools(backend: Publishing()))
        let mcp = MCPOverHTTP(server: server, reading: server, activity: await MainActor.run { ServerActivity() })
        let router = mcp.routes()
        let maxim = try account("maxim"), zoe = try account("zoe")
        let (token, secret) = try authorizer.tokens.add(name: "agent", rights: TokenPreset.agent.rights, account: maxim)
        let (_, nobodys) = try authorizer.tokens.add(name: "studio", rights: TokenPreset.agent.rights)

        func send(_ message: JSONValue, _ secret: String, session: String?) async throws -> HTTPResponse {
            await router.handle(try request("POST", "/mcp", secret: secret,
                                            headers: session.map { ["mcp-session-id": $0] } ?? [:], body: message.encoded()))
        }
        func open(_ secret: String) async throws -> String {
            let opening = try await send(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                          "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "zoe"]]],
                                         secret, session: nil)
            return try XCTUnwrap(opening.headers["mcp-session-id"])
        }
        func call(_ tool: String, _ more: [String: JSONValue] = [:], _ secret: String, _ session: String) async throws -> String {
            let arguments = more.merging(["module": .string(module.hex)]) { $1 }
            let answer = try await send(["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                         "params": ["name": .string(tool), "arguments": .object(arguments)]],
                                        secret, session: session)
            return String(decoding: answer.body, as: UTF8.self)
        }

        let session = try await open(secret)
        // The name an agent gives itself is the board's, not the revision's.
        _ = try await call("ghidra_take", ["agent": "zoe"], secret, session)
        for tool in ["ghidra_publish", "ghidra_done"] {
            let said = try await call(tool, [:], secret, session)
            XCTAssertTrue(said.contains("maxim"), said)
            XCTAssertFalse(said.contains("zoe"), said)
            for name in ["by", "agent", "publisher", "login", "account"] {
                let named = try await call(tool, [name: "zoe"], secret, session)
                XCTAssertTrue(named.contains("takes no argument"), named)
            }
        }
        let reasoned = try await call("ghidra_publish", ["entry_reasons": ["account": "zoe"]], secret, session)
        XCTAssertTrue(reasoned.contains("maxim") && !reasoned.contains("zoe"), reasoned)
        let studio = try await call("ghidra_publish", [:], nobodys, try await open(nobodys))
        XCTAssertTrue(studio.contains("token") && studio.contains("studio"), studio)
        XCTAssertFalse(studio.contains("account"), studio)

        // Given to somebody else in the middle of a session: the next publish is theirs.
        try authorizer.tokens.give(token.id, to: zoe.id)
        let given = try await call("ghidra_publish", [:], secret, session)
        XCTAssertTrue(given.contains("zoe") && !given.contains("maxim"), given)
    }

    /// Two accounts' publishes under way at once, each held until the other has begun.
    func testTwoAccountsPublishingAtOnceKeepTheirOwn() async throws {
        let met = Meeting(of: 2)
        let server = AgentServer(info: AgentServerInfo(name: "byteripper-server", version: "1"),
                                 tools: GhidraTools.tools(backend: Publishing(met: met)))
        let router = MCPOverHTTP(server: server, reading: server, activity: await MainActor.run { ServerActivity() }).routes()
        let hello: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "agent"]]]
        var sessions: [(login: String, secret: String, session: String)] = []
        for login in ["maxim", "zoe"] {
            let (_, secret) = try authorizer.tokens.add(name: "agent", rights: TokenPreset.agent.rights, account: try account(login))
            let opening = await router.handle(try request("POST", "/mcp", secret: secret, body: hello.encoded()))
            sessions.append((login, secret, try XCTUnwrap(opening.headers["mcp-session-id"])))
        }
        let publish: JSONValue = ["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                  "params": ["name": "ghidra_publish", "arguments": ["module": .string(module.hex)]]]
        let requests = try sessions.map { ($0.login, try request("POST", "/mcp", secret: $0.secret,
                                                                 headers: ["mcp-session-id": $0.session], body: publish.encoded())) }
        try await withThrowingTaskGroup(of: (String, String).self) { group in
            for (login, request) in requests {
                group.addTask { (login, String(decoding: await router.handle(request).body, as: UTF8.self)) }
            }
            for try await (login, said) in group {
                XCTAssertTrue(said.contains(login), said)
                XCTAssertFalse(said.contains(login == "maxim" ? "zoe" : "maxim"), said)
            }
        }
    }

    /// The local socket sets nobody.
    func testNoTokenIsNoPublisher() { XCTAssertNil(GhidraHost.publisher) }

    // MARK: - The store's route

    func testARecordedRevisionIsTheTokensOwnersAndStaysSo() async throws {
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let router = try CASService(store: store).routes()
        let maxim = try account("maxim", .admin), zoe = try account("zoe", .admin)
        let (token, secret) = try authorizer.tokens.add(name: "script", rights: TokenPreset.admin.rights, account: maxim)
        let path = "/cas/v1/reviews/\(module.hex)"
        // A revision is recorded for an analysis: without one the next takes its number.
        func record(_ text: String) async throws {
            let review = try store.putObject(Data(text.utf8))
            let body = Data(#"""
            {"reading": {"rev": 0, "review": "\#(review.hex)", "publisher": {"account": "zoe"}},
             "by": "zoe", "publisher": {"account": "zoe"}, "login": "zoe"}
            """#.utf8)
            let answer = await router.handle(try request("POST", path, secret: secret,
                                                         query: ["by": "zoe", "login": "zoe"], body: body))
            XCTAssertEqual(answer.status.code, 200, String(decoding: answer.body, as: UTF8.self))
            let rev = try XCTUnwrap(try store.reviewHistory(module: module)?.revisions.last?.rev)
            let artifact = try JSONSerialization.data(withJSONObject: [
                "functions": [["entry": "0x10", "name": "F\(rev)", "c": "void F(void) {}"]], "types": []])
            try store.putAnalysis(module: ModuleIdentity(sha256: module, size: 6, name: "Module"),
                                  recipe: AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java"),
                                  artifact: artifact, reading: AnalysisReading(rev: rev, review: review))
        }
        try await record("one")
        try authorizer.tokens.give(token.id, to: zoe.id)
        try await record("two")
        let history = try XCTUnwrap(try store.reviewHistory(module: module))
        XCTAssertEqual(history.revisions.map { $0.publisher?.account }, ["maxim", "zoe"],
                       "the token's owner at each publish, and the first one's stays")

        // Whoever may read sees it, by login alone; nobody without a token does.
        let bob = try authorizer.accounts.add(login: "bob", name: "", role: .user, temporaryPassword: "correct horse")
        let (_, reader) = try authorizer.tokens.add(name: "app", rights: [.casRead], account: bob)
        for path in [path, "/cas/v1/analyses/\(module.hex)", "/cas/v1/analyses"] {
            let read = await router.handle(try request("GET", path, secret: reader))
            let text = String(decoding: read.body, as: UTF8.self)
            XCTAssertTrue(text.contains("maxim"), text)
            XCTAssertFalse(text.contains("Person") || text.contains(token.id) || text.contains("maxim/script"), text)
            let anonymous = await router.handle(try request("GET", path, secret: nil))
            XCTAssertEqual(anonymous.status.code, 401, path)
            XCTAssertFalse(String(decoding: anonymous.body, as: UTF8.self).contains("maxim"), path)
        }
    }

    // MARK: - The console

    /// The summary of a catalogue row names the newest revision's publisher,
    /// and under a job's the one it was made from.
    func testTheConsolesSummarySaysWhoPublished() async throws {
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let rows = [("one", RevisionPublisher.agent(of: "maxim", token: "t")), ("two", .republish)]
        for (rev, row) in rows.enumerated() {
            let review = try store.putObject(Data(row.0.utf8))
            try store.recordRevision(module: module, reading: AnalysisReading(rev: 0, review: review), by: "agent", publisher: row.1)
            let artifact = try JSONSerialization.data(withJSONObject: [
                "functions": [["entry": "0x10", "name": "F\(rev)", "c": "void F(void) {}"]], "types": []])
            try store.putAnalysis(module: ModuleIdentity(sha256: module, size: 6, name: "Module"),
                                  recipe: AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java"),
                                  artifact: artifact, reading: AnalysisReading(rev: rev + 1, review: review))
        }
        let answer = try JSONSerialization.jsonObject(with: await Server.moduleSummary(store, module.hex)) as? [String: Any]
        let published = try XCTUnwrap(answer?["published"] as? [[String: Any]])
        XCTAssertEqual(published.map { $0["revision"] as? Int }, [2, 1])
        XCTAssertEqual(published.map { $0["publisher"] as? [String: String] }, [["job": "republish"], ["account": "maxim"]])
    }
}
