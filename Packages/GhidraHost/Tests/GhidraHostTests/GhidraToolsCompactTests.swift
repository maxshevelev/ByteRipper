import AgentKit
import Foundation
import XCTest
@testable import GhidraHost

/// The tools' compact answers: what an agent has not already got, and
/// `verbose` for the answer as the owner gives it. No Ghidra.
final class GhidraToolsCompactTests: XCTestCase {
    private func value(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }

    private let identity = #""module":"aa","project":"p","program":"M.efi","language":"x86:LE:64:default","image_base":"0x0""#

    func testTheIdentityGoesExceptWhereTheLanguageIsLearned() throws {
        let answer = try value("{\(identity),\"name\":\"X\"}")
        let compact = GhidraTools.compact(answer, tool: "ghidra_rename", arguments: [:])
        XCTAssertEqual(compact, try value(#"{"name":"X"}"#))
        let open = GhidraTools.compact(answer, tool: "ghidra_open", arguments: [:])
        XCTAssertEqual(open, try value(#"{"name":"X","language":"x86:LE:64:default"}"#))
        // A `module` that is not the owner's identity stays.
        let proposal = try value(#"{"module":"bb","state":"open"}"#)
        XCTAssertEqual(GhidraTools.compact(proposal, tool: "ghidra_rename", arguments: [:]), proposal)
    }

    /// A record's write answers the rows it wrote, not the table (issue cb9dd8dd).
    func testARecordWriteAnswersTheRowsItWrote() throws {
        let answer = try value("""
            {\(identity),"unanswered":["gpio"],"warnings":[],"records":[{"id":"host_commands","status":"partial",
             "key":["ports","cmd"],"columns":[{"id":"cmd"}],"note":"a long note","row_count":3,"next":null,
             "rows":[{"ports":"62/66","cmd":"0x80","effect":"a"},{"ports":"68/6C","cmd":"0x45","effect":"b"},
                     {"ports":"68/6C","cmd":"0x46","effect":"c"}]}]}
            """)
        let expected = try value("""
            {"unanswered":["gpio"],"warnings":[],"records":[{"id":"host_commands","status":"partial","row_count":3,
             "next":null,"rows":[{"ports":"68/6C","cmd":"0x45","effect":"b"}],"rows_left_out":2}]}
            """)
        for cmd in [JSONValue.string("0x45"), .int(0x45)] {
            let patch: JSONValue = .array([.object(["ports": "68/6C", "cmd": cmd, "effect": "b"])])
            XCTAssertEqual(GhidraTools.compact(answer, tool: "ghidra_set_record", arguments: ["patch": patch]), expected)
        }
    }

    /// A batch of renames, comments or equates repeats the call's identity in
    /// every item; compact, it is in none, and what each item did stays.
    func testBatchItemsLoseTheIdentityTheyRepeat() throws {
        let answer = try value("""
            {\(identity),"items":[{\(identity),"address":"0x10","ok":true},
                                   {\(identity),"address":"0x20","ok":true,"variable":{\(identity),"name":"v"}},
                                   {"ok":false,"error":"no"}]}
            """)
        let rows = """
            [{"address":"0x10","ok":true},{"address":"0x20","ok":true,"variable":{"name":"v"}},{"ok":false,"error":"no"}]
            """
        for tool in ["ghidra_rename_variable", "ghidra_comment", "ghidra_equate"] {
            let compact = GhidraTools.compact(answer, tool: tool, arguments: [:])
            XCTAssertEqual(compact, try value("{\"items\":\(rows)}"), tool)
            let single = try value("{\(identity),\"address\":\"0x10\",\"equate\":{\(identity),\"name\":\"N\"}}")
            XCTAssertEqual(GhidraTools.compact(single, tool: tool, arguments: [:]),
                           try value(#"{"address":"0x10","equate":{"name":"N"}}"#), tool)
        }
        // Other tools' rows are left as they are: there a row's identity can be its content.
        let rowsKept = GhidraTools.compact(answer, tool: "ghidra_rename", arguments: [:])
        XCTAssertEqual(rowsKept.objectValue?["items"]?.arrayValue?.first?.objectValue?["project"], .string("p"))
    }

    /// `verbose: true` answers as the owner did: every item keeps its identity.
    func testVerboseBatchKeepsEveryIdentity() async throws {
        let owner = try value("{\(identity),\"items\":[{\(identity),\"ok\":true}]}")
        let tool = GhidraTools.compacted(AgentTool(name: "ghidra_comment", title: "t", description: "d",
                                                   inputSchema: AgentSchema.object([:]),
                                                   annotations: .init(readOnly: false, destructive: false, idempotent: false)) { _ in
            .json(owner)
        })
        let verbose = try await tool.run(AgentCall(tool: "ghidra_comment",
                                                   arguments: AgentArguments(["verbose": .bool(true)])))
        guard case .json(let full) = verbose else { return XCTFail("not JSON") }
        XCTAssertEqual(full, owner)
        let compact = try await tool.run(AgentCall(tool: "ghidra_comment", arguments: AgentArguments([:])))
        guard case .json(let short) = compact else { return XCTFail("not JSON") }
        XCTAssertEqual(short, try value(#"{"items":[{"ok":true}]}"#))
    }

    func testSettledProposalsAreLeftOutOrShort() throws {
        let list = try value("""
            [{"id":"1","state":"open","names":["A"],"reason":"long","votes":[]},
             {"id":"2","state":"applied","names":["B"],"reason":"long","votes":[],"decided":"t","author":"x","origins":[]},
             {"id":"3","state":"agreed","names":["C"],"reason":"long"}]
            """)
        let live = GhidraTools.compact(list, tool: "ghidra_type_proposals", arguments: [:])
        XCTAssertEqual(live.arrayValue?.compactMap { $0["id"]?.stringValue }, ["1", "3"])
        XCTAssertEqual(live.arrayValue?.first?["reason"]?.stringValue, "long")
        let all = GhidraTools.compact(list, tool: "ghidra_type_proposals", arguments: ["state": .string("applied")])
        XCTAssertEqual(all.arrayValue?[1], try value(#"{"id":"2","state":"applied","names":["B"],"decided":"t","author":"x"}"#))
    }

    func testAFunctionsCommentsAreOnlyThoseItsCDoesNotPrint() throws {
        let answer = try value("""
            {"c":"/* The plate.\\n   Second line. */\\nvoid F(void)\\n{\\n  /* Read the header, wrapped by the\\n     decompiler. */\\n  x = 1;\\n}\\n",
             "plate":"The plate.\\nSecond line.",
             "comments":[{"address":"0x10","kind":"plate","text":"The plate.\\nSecond line."},
                         {"address":"0x12","kind":"pre","text":"Read the header, wrapped by the decompiler."},
                         {"address":"0x20","kind":"eol","text":"Not printed anywhere."}]}
            """)
        let compact = GhidraTools.compact(answer, tool: "ghidra_function", arguments: [:])
        XCTAssertEqual(compact["plate"]?.stringValue, "The plate.\nSecond line.")
        XCTAssertEqual(compact["comments"]?.arrayValue?.compactMap { $0["address"]?.stringValue }, ["0x20"])
    }

    func testAnInstructionKeepsOnlyWhatItsRowDoesNotSay() throws {
        let answer = try value("""
            {"entry":"0x2508","instructions":[
              {"address":"0x2508","bytes":"4C 89","text":"MOV","references":[]},
              {"address":"0x2530","bytes":"4C 8B","text":"MOV R9",
               "references":[{"from":"0x2530","function":"0x2508","to":"0x11820","type":"READ"},
                             {"from":"0x2530","function":"0x3000","to":"0x3000","type":"CALL"}]}]}
            """)
        let compact = GhidraTools.compact(answer, tool: "ghidra_disassembly", arguments: [:])
        let rows = try XCTUnwrap(compact["instructions"]?.arrayValue)
        XCTAssertNil(rows[0]["references"])
        XCTAssertEqual(rows[0]["bytes"]?.stringValue, "4C 89")
        XCTAssertEqual(rows[1]["references"], try value(#"[{"to":"0x11820","type":"READ"},{"function":"0x3000","to":"0x3000","type":"CALL"}]"#))
    }

    /// The tool takes `verbose`, passes it on to nobody, and answers in full with it.
    func testVerboseAnswersAsTheOwnerDoes() async throws {
        let full = try value("{\(identity),\"instructions\":[{\"address\":\"0x1\",\"references\":[]}],\"entry\":\"0x1\"}")
        let tool = AgentTool(name: "ghidra_disassembly", description: "Reads.",
                             inputSchema: AgentSchema.object(["address": AgentSchema.string("At.")])) { call in
            XCTAssertNil(call.arguments.values["verbose"])
            return .json(full)
        }
        let compacted = GhidraTools.compacted(tool)
        let verbose = try await compacted.run(AgentCall(tool: tool.name, arguments: AgentArguments(["verbose": .bool(true)])))
        XCTAssertEqual(verbose, .json(full))
        let short = try await compacted.run(AgentCall(tool: tool.name, arguments: AgentArguments([:])))
        XCTAssertEqual(short, .json(try value(#"{"instructions":[{"address":"0x1"}],"entry":"0x1"}"#)))
    }

    /// `ghidra_modules` with `busy`: only the modules leased or running, and
    /// one line when none is.
    func testBusyModulesAnswerOnlyThoseInWork() throws {
        let rows = Data(#"[{"module":"a","leased":true,"running":true},{"module":"b","leased":false,"running":false},{"module":"c","running":true}]"#.utf8)
        let busy = try JSONValue.parse(GhidraTools.busyModules(rows))
        XCTAssertEqual(busy["all_free"], .bool(false))
        XCTAssertEqual(busy["modules"], .int(3))
        XCTAssertEqual(busy["busy"]?.arrayValue?.compactMap { $0["module"]?.stringValue }, ["a", "c"])
        let free = try JSONValue.parse(GhidraTools.busyModules(Data(#"[{"module":"b","leased":false,"running":false}]"#.utf8)))
        XCTAssertEqual(free, try value(#"{"all_free":true,"modules":1}"#))
    }

    /// `ghidra_modules` in pages: every row of 245 modules was past the
    /// answer's bound, and the tool answered nothing.
    func testModulesComeInPagesUnderTheBound() throws {
        let rows = (0..<300).map { index -> [String: Any] in
            ["module": String(format: "%064x", index), "name": index == 7 ? "IT5507E EC (Legion 7 NM-E681)" : "Module\(index)",
             "padding": String(repeating: "x", count: 500)]
        }
        let data = try JSONSerialization.data(withJSONObject: rows)
        let first = try JSONValue.parse(GhidraTools.pagedModules(data, module: nil, search: nil, limit: 500, after: nil))
        let page = try XCTUnwrap(first["modules"]?.arrayValue)
        XCTAssertEqual(first["total"], .int(300))
        XCTAssertEqual(first["truncated"]?.stringValue, "size")
        XCTAssertLessThan(try GhidraTools.pagedModules(data, module: nil, search: nil, limit: 500, after: nil).count, 98_304)
        let next = try XCTUnwrap(first["next"]?.stringValue)
        XCTAssertEqual(next, String(page.count))
        // The pages together are every row, once.
        var seen = page.count
        var after: String? = next
        while let cursor = after {
            let more = try JSONValue.parse(GhidraTools.pagedModules(data, module: nil, search: nil, limit: 500, after: cursor))
            seen += more["modules"]?.arrayValue?.count ?? 0
            after = more["next"]?.stringValue
        }
        XCTAssertEqual(seen, 300)
        // A limit, a name, a module.
        let two = try JSONValue.parse(GhidraTools.pagedModules(data, module: nil, search: nil, limit: 2, after: "4"))
        XCTAssertEqual(two["modules"]?.arrayValue?.compactMap { $0["name"]?.stringValue }, ["Module4", "Module5"])
        XCTAssertEqual(two["next"]?.stringValue, "6")
        XCTAssertNil(two["truncated"])
        let named = try JSONValue.parse(GhidraTools.pagedModules(data, module: nil, search: "nm-e681", limit: 100, after: nil))
        XCTAssertEqual(named["modules"]?.arrayValue?.count, 1)
        XCTAssertEqual(named["next"], .null)
        let one = try JSONValue.parse(GhidraTools.pagedModules(data, module: String(format: "%064x", 7).prefix(64).description,
                                                                search: nil, limit: 100, after: nil))
        XCTAssertEqual(one["modules"]?.arrayValue?.first?["name"]?.stringValue, "IT5507E EC (Legion 7 NM-E681)")
        XCTAssertThrowsError(try GhidraTools.pagedModules(data, module: nil, search: nil, limit: 100, after: "x"))
    }

    /// A reader's list: the published modules, without who works on what.
    func testAReadersModulesAreThePublishedOnes() throws {
        let rows = Data(#"[{"module":"a","name":"A","leased":true,"holder":"mac","published":{"revision":3,"writes":9}},{"module":"b","name":"B","leased":true}]"#.utf8)
        XCTAssertEqual(try JSONValue.parse(GhidraTools.publishedModules(rows)),
                       try JSONValue.parse(Data(#"[{"module":"a","name":"A","published":{"revision":3}}]"#.utf8)))
    }
}
