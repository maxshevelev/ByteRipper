import Foundation
import XCTest
@testable import AgentKit

/// What a relay answers for its server while the server is away: a session
/// opened with no tools whose lists may change, never a refused handshake.
final class RelayStandInTests: XCTestCase {
    private let info = AgentServerInfo(name: "byteripper", version: "relay")

    private func answer(_ text: String, lists: RelayStandIn.Lists = .all) throws -> JSONValue? {
        try RelayStandIn.answer(to: Data(text.utf8), info: info, instructions: "Not running.", lists: lists)
            .map { try JSONValue.parse($0.dropLast()) }
    }

    func testALegacyHandshakeIsAnsweredWithListsThatCanChange() throws {
        let opened = try XCTUnwrap(answer(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        XCTAssertEqual(opened["id"], 0)
        XCTAssertEqual(opened["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(opened["result"]?["capabilities"]?["tools"]?["listChanged"], true)
        XCTAssertEqual(opened["result"]?["instructions"], "Not running.")
    }

    func testAModernDiscoveryAndListCarryWhatTheSpecificationRequires() throws {
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}"#
        let discover = try XCTUnwrap(answer(#"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(meta)}}"#))
        XCTAssertEqual(discover["result"]?["resultType"], "complete")
        XCTAssertEqual(discover["result"]?["ttlMs"], 0)
        XCTAssertEqual(discover["result"]?["cacheScope"], "public")
        let list = try XCTUnwrap(answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(meta)}}"#))
        XCTAssertEqual(list["result"]?["tools"], .array([]))
        XCTAssertEqual(list["result"]?["ttlMs"], 0, "kept by nobody: the next ask may find the server")
    }

    func testACallANotificationAndAnUnknownMethodAreLeftToTheRelay() throws {
        XCTAssertNil(try answer(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"documents"}}"#))
        XCTAssertNil(try answer(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(try answer(#"{"jsonrpc":"2.0","id":3,"method":"subscriptions/listen"}"#))
    }

    func testTheListsChangedLinesAreOnePerList() throws {
        let lines = String(decoding: RelayStandIn.listsChanged(.all), as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(try lines.map { try JSONValue.parse(Data($0.utf8))["method"]?.stringValue },
                       ["notifications/tools/list_changed", "notifications/prompts/list_changed",
                        "notifications/resources/list_changed"])
        XCTAssertEqual(String(decoding: RelayStandIn.listsChanged(.tools), as: UTF8.self),
                       #"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"# + "\n")
    }

    /// A server with tools only: the stand-in declares no other list and
    /// answers none, so a client never asks the server for one it lacks.
    func testAServerWithToolsOnlyIsStoodInForWithToolsOnly() throws {
        let opened = try XCTUnwrap(answer(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
                                          lists: .tools))
        XCTAssertEqual(opened["result"]?["capabilities"], ["tools": ["listChanged": true]])
        XCTAssertNil(try answer(#"{"jsonrpc":"2.0","id":1,"method":"prompts/list"}"#, lists: .tools))
    }

    /// The session keeps the stand-in's instructions, so they are the
    /// server's own when the relay has them, and say the guidance is missing
    /// when it has not.
    func testTheInstructionsAreTheServersWhenTheRelayKeptThem() {
        let kept = RelayStandIn.instructions(kept: "Use ghidra_take first.", away: "Not running.")
        XCTAssertTrue(kept.hasPrefix("Use ghidra_take first.\n\nNot running."), kept)
        let none = RelayStandIn.instructions(kept: nil, away: "Not running.")
        XCTAssertTrue(none.hasPrefix("Not running."), none)
        XCTAssertTrue(none.contains("next conversation"), none)
    }

    /// Kept from a handshake's answer only, and read back by a relay started later.
    func testTheCacheKeepsAHandshakesInstructionsAcrossRelays() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("instructions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = RelayStandIn.InstructionsCache(url: url)
        cache.remember(answer: Data(#"{"jsonrpc":"2.0","id":5,"result":{"content":[],"instructions":"not a handshake"}}"#.utf8))
        XCTAssertNil(cache.load())
        cache.remember(answer: Data(#"{"jsonrpc":"2.0","id":0,"result":{"protocolVersion":"2025-06-18","instructions":"Real guidance."}}"#.utf8))
        XCTAssertEqual(RelayStandIn.InstructionsCache(url: url).load(), "Real guidance.")
    }
}
