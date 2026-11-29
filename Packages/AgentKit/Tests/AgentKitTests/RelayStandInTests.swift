import Foundation
import XCTest
@testable import AgentKit

/// What a relay answers for its server while the server is away: a session
/// opened with no tools whose lists may change, never a refused handshake.
final class RelayStandInTests: XCTestCase {
    private let info = AgentServerInfo(name: "byteripper", version: "relay")

    private func answer(_ text: String) throws -> JSONValue? {
        try RelayStandIn.answer(to: Data(text.utf8), info: info, instructions: "Not running.")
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
        let lines = String(decoding: RelayStandIn.listsChanged, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(try lines.map { try JSONValue.parse(Data($0.utf8))["method"]?.stringValue },
                       ["notifications/tools/list_changed", "notifications/prompts/list_changed",
                        "notifications/resources/list_changed"])
    }
}
