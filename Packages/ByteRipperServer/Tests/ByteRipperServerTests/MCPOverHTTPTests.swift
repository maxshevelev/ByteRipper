import AgentKit
import Foundation
import GhidraHost
import HTTPService
import ServerMCP
import XCTest

/// The server's MCP over HTTP: the tools of the local socket, behind a token
/// with the `agent` right, each call made by that token's name.
final class MCPOverHTTPTests: XCTestCase {
    /// A tool that answers who the call is made by, as `GhidraHost` sees it.
    static let whoTool = AgentTool(name: "who", description: "Who calls.") { _ in
        .text(GhidraHost.caller ?? "nobody")
    }

    static func server() -> AgentServer {
        AgentServer(info: AgentServerInfo(name: "byteripper-server", version: "1"), tools: [whoTool])
    }

    let agent = HTTPPrincipal(id: "t1", name: "ec-manager", rights: [.casRead, .agent])
    let other = HTTPPrincipal(id: "t2", name: "studio-mac", rights: [.casRead, .agent])

    func request(_ message: JSONValue, by principal: HTTPPrincipal?, session: String? = nil,
                 method: String = "POST") -> HTTPRequest {
        var headers = ["content-type": "application/json"]
        if let session { headers["mcp-session-id"] = session }
        return HTTPRequest(method: method, path: "/mcp", headers: headers, body: message.encoded(), principal: principal)
    }

    func testASessionCallsAToolAsTheTokensName() async throws {
        let mcp = MCPOverHTTP(server: Self.server(), activity: await MainActor.run { ServerActivity() })
        let router = mcp.routes()
        let opening = await router.handle(request(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                   "params": ["protocolVersion": "2025-06-18",
                                                              "clientInfo": ["name": "claude-code"]]],
                                                  by: agent))
        XCTAssertEqual(opening.status.code, 200, String(decoding: opening.body, as: UTF8.self))
        let session = try XCTUnwrap(opening.headers["mcp-session-id"])
        XCTAssertEqual(try JSONValue.parse(opening.body)["id"], 1)

        let initialized = await router.handle(request(["jsonrpc": "2.0", "method": "notifications/initialized"],
                                                      by: agent, session: session))
        XCTAssertEqual(initialized.status.code, 202)

        let listed = await router.handle(request(["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
                                                 by: agent, session: session))
        let names = try JSONValue.parse(listed.body)["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(names, ["who"])

        let called = await router.handle(request(["jsonrpc": "2.0", "id": "c", "method": "tools/call",
                                                  "params": ["name": "who", "arguments": [:]]],
                                                 by: agent, session: session))
        let text = try JSONValue.parse(called.body)["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
        XCTAssertEqual(text, "ec-manager", "the call is made by the token's name")

        // Another token cannot use the session.
        let foreign = await router.handle(request(["jsonrpc": "2.0", "id": 3, "method": "tools/list"],
                                                  by: other, session: session))
        XCTAssertEqual(foreign.status.code, 404)

        // Ended, it is gone.
        let ended = await router.handle(request(.null, by: agent, session: session, method: "DELETE"))
        XCTAssertEqual(ended.status.code, 200)
        let after = await router.handle(request(["jsonrpc": "2.0", "id": 4, "method": "tools/list"],
                                                by: agent, session: session))
        XCTAssertEqual(after.status.code, 404)
        let count = await mcp.sessionCount
        XCTAssertEqual(count, 0)
    }

    /// A request without a session — the modern era's — is served on a
    /// connection of its own, and leaves no session behind.
    func testARequestWithoutASessionIsAnsweredAlone() async throws {
        let mcp = MCPOverHTTP(server: Self.server(), activity: await MainActor.run { ServerActivity() })
        let answer = await mcp.routes().handle(request(
            ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
             "params": ["name": "who", "arguments": [:],
                        "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                  "io.modelcontextprotocol/clientInfo": ["name": "probe", "version": "1"]]]],
            by: other))
        XCTAssertEqual(answer.status.code, 200, String(decoding: answer.body, as: UTF8.self))
        XCTAssertNil(answer.headers["mcp-session-id"])
        let body = try JSONValue.parse(answer.body)
        XCTAssertEqual(body["id"], 7, "\(body)")
        let count = await mcp.sessionCount
        XCTAssertEqual(count, 0)
    }

    /// Only a token with the `agent` right reaches the route.
    @MainActor
    func testTheRouteAsksForTheAgentRight() {
        let mcp = MCPOverHTTP(server: Self.server(), activity: ServerActivity())
        let access = mcp.routes().route(method: "POST", path: "/mcp")?.access
        XCTAssertEqual(access, .rights([.agent]))
        let app = HTTPPrincipal(id: "a", name: "app", rights: [.casRead, .casWrite, .ghidraUse])
        XCTAssertThrowsError(try app.require(.agent))
    }
}
