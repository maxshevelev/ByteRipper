import AgentKit
import CodeAnalysis
import Foundation
@testable import GhidraHost
import HTTPService
import ServerAuth
import ServerMCP
import XCTest
@testable import ByteRipperServer

/// Who may let a module's kept project go, and what a refusal leaves
/// (`Design/TOOL_CONTRACTS.md` §2.1). No Ghidra: `StandInOwner`.
final class ForgetProjectTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var owner: StandInOwner!
    private var store: ContentStore!
    private var module: SHA256Digest { owner.module }

    private let admin = GhidraHost.ForgetCaller(holder: "admin", name: "max (token admin)", administers: true)
    private func agent(_ holder: String) -> GhidraHost.ForgetCaller { .init(holder: holder, name: holder, administers: false) }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ForgetProjectTests-\(UUID().uuidString)", isDirectory: true)
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        owner = try await StandInOwner("Module", projects: projects)
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: projects, ghidraHome: directory.appendingPathComponent("none"),
                                               holder: "local"), writer: store)
        await host.setOwnerSilence(1)
        await host.setPublishPatience(0.5)
    }

    override func tearDown() async throws {
        owner.end()
        try? FileManager.default.removeItem(at: directory)
    }

    private func refusal(_ caller: GhidraHost.ForgetCaller, line: UInt = #line) async -> GhidraHostError? {
        do {
            _ = try await host.forget(module, by: caller)
            XCTFail("not refused", line: line)
        } catch let error as GhidraHostError { return error } catch { XCTFail("\(error)", line: line) }
        return nil
    }

    private var isKept: Bool { FileManager.default.fileExists(atPath: owner.folder.path) }

    /// A project the store keeps for revision 1: the module is published.
    private func keepInStore() throws {
        let zip = directory.appendingPathComponent("\(UUID().uuidString).zip")
        try Data("a project".utf8).write(to: zip)
        try store.putProject(module: module, file: zip, rev: 1, artifact: SHA256Digest(data: Data()), review: nil,
                             environment: .init(ghidra: "12.2", languagePatch: nil, types: nil, passes: [],
                                                recipe: "r", ownerBuild: nil))
    }

    private static func journal(_ module: SHA256Digest) throws -> Data {
        let object = SHA256Digest(data: Data("object".utf8))
        var journal = PublishJournal(
            id: "1-first", module: module, by: "agent", startedAt: "2026-12-13T05:41:06Z", planned: 1, reviewed: true,
            takeTypeConflicts: false, take: .none, offered: [], exported: object, document: object, description: object,
            identity: ModuleIdentity(sha256: module, size: 1, name: "Module", kind: "PE32", language: "x86",
                                     imageBase: "0x0", phase: "dxe", ec: nil),
            recipe: AnalysisRecipe(id: "code-v14", exporter: 14, ghidra: "12.2", script: "ExportCode.java"),
            source: SourceIdentity(path: nil, document: nil, node: nil), replace: false, typeConflicts: [],
            typeConflictsTaken: [], typeConflictOrigins: [:])
        journal.files = []
        return try JSONEncoder().encode(journal)
    }

    func testAPublishedModulesProjectIsAnAdministratorsAlone() async throws {
        try keepInStore()
        // Nobody's, then the holder's: refused, and nothing has moved or stopped.
        for held in [false, true] {
            if held { try await host.take(module, holder: "one") }
            for caller in [agent("one"), agent("two")] {
                let told = await refusal(caller)
                XCTAssertEqual(told?.code, "administrator_only", "\(caller.name), held \(held)")
                XCTAssertEqual(told?.status, 409)
                XCTAssertFalse(told?.message.contains("in work by") == true, "who holds it is not said to one without the right")
            }
            let lease = await host.workLease(module)
            XCTAssertEqual(lease?.holder, held ? "one" : nil)
            XCTAssertTrue(owner.process.isRunning)
            XCTAssertTrue(isKept)
        }
        // An administrator closes the lease first; then the store's copy goes too.
        let told = await refusal(admin)
        XCTAssertEqual(told?.code, "held_by_another")
        XCTAssertTrue(told?.message.contains("close its lease") == true, told?.message ?? "")
        XCTAssertTrue(owner.process.isRunning)
        _ = try await host.closeLease(module, by: "admin")
        XCTAssertFalse(isKept)
        let agents = await refusal(agent("one"))
        XCTAssertEqual(agents?.code, "administrator_only", "kept in the store alone")
        let gone = try await host.forget(module, by: admin)
        XCTAssertNil(gone.folder)
        XCTAssertNotNil(gone.storeCopy)
        XCTAssertNil(try store.project(module: module), "the next open would bring the same program back")
        let nothing = await refusal(admin)
        XCTAssertEqual(nothing?.status, 404)
        // The holder still hears of the close.
        do {
            _ = try await host.write(module, "/v1/rename/function", body: Data("{}".utf8), holder: "one")
            XCTFail("written")
        } catch { XCTAssertTrue("\(error)".contains("closed by admin"), "\(error)") }
    }

    func testAnAdministratorLetsAFreePublishedProjectGo() async throws {
        try keepInStore()
        let gone = try await host.forget(module, by: admin)
        XCTAssertNotNil(gone.folder)
        XCTAssertNotNil(gone.storeCopy)
        XCTAssertFalse(isKept)
        XCTAssertFalse(owner.process.isRunning)
        XCTAssertFalse(String(decoding: gone.answer.encoded(), as: UTF8.self).contains("/"), "no path of the server")
    }

    func testAModuleNeverPublishedIsItsHoldersOrAnyones() async throws {
        try await host.take(module, holder: "one")
        for caller in [agent("two"), admin] {
            let told = await refusal(caller)
            XCTAssertTrue(told?.message.contains("in work by one") == true, told?.message ?? "")
        }
        XCTAssertTrue(owner.process.isRunning)
        _ = try await host.forget(module, by: agent("one"))
        XCTAssertFalse(isKept)
        let lease = await host.workLease(module)
        XCTAssertNil(lease)
        let nothing = await refusal(agent("one"))
        XCTAssertEqual(nothing?.status, 404)
    }

    func testAFreeModuleNeverPublishedIsAnyones() async throws {
        _ = try await host.forget(module, by: agent("two"))
        XCTAssertFalse(isKept)
    }

    /// The tool's way in: what the call's token may do, and the local socket,
    /// which names nobody.
    func testTheToolsCallerIsAnAdministratorByItsTokenOnly() async throws {
        try keepInStore()
        do {
            _ = try await host.forgetModule(module)
            XCTFail("the local socket let a published project go")
        } catch let error as GhidraHostError { XCTAssertEqual(error.code, "administrator_only") }
        XCTAssertTrue(isKept)
        _ = try await GhidraHost.$callerAdministers.withValue(true) { try await self.host.forgetModule(self.module) }
        XCTAssertFalse(isKept)
    }

    func testAFirstPublishInItsJournalCounts() async throws {
        try store.putJournal(id: "1-first", data: try Self.journal(module))
        let told = await refusal(agent("one"))
        XCTAssertEqual(told?.code, "administrator_only")
        XCTAssertTrue(owner.process.isRunning)
    }

    func testAStoreThatCannotBeReadLetsNothingGo() async throws {
        try store.putJournal(id: "1-torn", data: Data("{".utf8))
        let told = await refusal(agent("one"))
        XCTAssertEqual(told?.code, "store_unreadable")
        XCTAssertFalse(told?.message.contains("/") == true, "no path, over MCP either: \(told?.message ?? "")")
        XCTAssertTrue(owner.process.isRunning)
        XCTAssertTrue(isKept)
    }

    /// Published while the owner was being stopped: refused in the turn, with
    /// the project, the lease and the losses as they are.
    func testARevisionStoredWhileTheOwnerStopsIsSeenInTheTurn() async throws {
        try await host.take(module, holder: "one")
        try Data(#"{"run":"r","number":6,"writes":[{"number":6,"kind":"type","places":["module"]}]}"#.utf8)
            .write(to: owner.folder.appendingPathComponent("write-record"))
        owner.busy = true
        let store = self.store!, journal = try Self.journal(module)
        await host.setSignalOwner {
            try? store.putJournal(id: "1-first", data: journal)
            return GhidraHost.signal($0, $1, of: $2)
        }
        let told = await refusal(agent("one"))
        XCTAssertEqual(told?.code, "administrator_only")
        XCTAssertTrue(told?.message.contains("writes_lost") == true, told?.message ?? "")
        XCTAssertFalse(owner.process.isRunning)
        XCTAssertTrue(isKept)
        let lease = await host.workLease(module)
        XCTAssertEqual(lease?.holder, "one")
        XCTAssertEqual(try store.journals().map(\.id), ["1-first"])
        let marked = await host.puttingAway.count
        XCTAssertEqual(marked, 0)
    }

    /// Another takes the module while the forget still reads: it keeps its
    /// lease and its project.
    func testATakeBeforeTheMoveKeepsLeaseAndProject() async throws {
        let host = self.host!, module = self.module
        await host.setWhileForgetReads { _ = try? await host.take(module, holder: "two") }
        for caller in [agent("one"), admin] {
            let told = await refusal(caller)
            XCTAssertTrue(told?.message.contains("in work by two") == true, told?.message ?? "")
            let lease = await host.workLease(module)
            XCTAssertEqual(lease?.holder, "two")
            XCTAssertTrue(isKept)
        }
    }

    /// The right is the token's: an agent of an administrator's account is
    /// refused over HTTP and over MCP, and a token with `admin` passes on both.
    func testOverHTTPAndMCPTheTokensRightDecides() async throws {
        try keepInStore()
        let authorizer = try ServerAuthorizer(database: ServerSchema.open(in: directory))
        let max = try authorizer.accounts.add(login: "max", name: "", role: .admin, level: .review, temporaryPassword: "correct horse")
        func secret(_ name: String, _ rights: Set<HTTPRight>) throws -> String {
            try authorizer.tokens.add(name: name, rights: rights, account: max).secret
        }
        let app = try secret("app", TokenPreset.app.rights), agent = try secret("agent", TokenPreset.agent.rights)
        let ops = try secret("ops", TokenPreset.admin.rights)
        let http = GhidraRoutes.routes(host: host, published: {})
        let server = AgentServer(info: AgentServerInfo(name: "byteripper-server", version: "1"), tools: GhidraTools.tools(backend: host))
        let mcp = MCPOverHTTP(server: server, reading: server, activity: await MainActor.run { ServerActivity() }).routes()
        func send(_ router: HTTPRouter, _ method: String, _ path: String, _ secret: String, _ body: Data = Data()) async throws -> HTTPResponse {
            var request = HTTPRequest(method: method, path: path, query: [:], headers: ["authorization": "Bearer \(secret)"],
                                      body: body, peer: "127.0.0.1:52000")
            request.principal = try authorizer.principal(for: request)
            return await router.handle(request)
        }
        let path = "/ghidra/v1/modules/\(module.hex)"
        let call: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                               "params": ["name": "ghidra_forget", "arguments": ["module": .string(module.hex)]]]

        let refused = try await send(http, "DELETE", path, app)
        XCTAssertEqual(refused.status.code, 409)
        XCTAssertTrue(String(decoding: refused.body, as: UTF8.self).contains("administrator_only"))
        let told = String(decoding: try await send(mcp, "POST", "/mcp", agent, call.encoded()).body, as: UTF8.self)
        XCTAssertTrue(told.contains("administrator_only"), told)
        XCTAssertTrue(isKept)
        XCTAssertTrue(owner.process.isRunning)

        let gone = try await send(http, "DELETE", path, ops)
        XCTAssertEqual(gone.status.code, 200, String(decoding: gone.body, as: UTF8.self))
        XCTAssertFalse(isKept)
        // Kept in the store once more, for the tool.
        try keepInStore()
        let tool = String(decoding: try await send(mcp, "POST", "/mcp", ops, call.encoded()).body, as: UTF8.self)
        XCTAssertTrue(tool.contains("store_copy_trashed") && !tool.contains("administrator_only"), tool)
        XCTAssertNil(try store.project(module: module))
    }
}
