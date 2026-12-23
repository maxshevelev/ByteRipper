import AgentDocuments
import AgentKit
import CodeAnalysis
import DumpHost
import Foundation
import GhidraHost
@testable import ServerMCP
import PlatformKit
import ServerRelay
import XCTest
@testable import ByteRipperServer

/// The local MCP the server serves (`Design/SERVER_HEADLESS_PLAN.md` §7): the
/// list an agent gets, the answers over a synthetic image, the socket a
/// client reaches it on, and the relay that carries stdio there.
@MainActor
final class ServerMCPTests: XCTestCase {
    private var directory: URL!
    private var registry: DocumentRegistry!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ServerMCPTests-\(UUID().uuidString)", isDirectory: true)
        registry = DocumentRegistry(uploads: directory.appendingPathComponent("Uploads"),
                                    file: directory.appendingPathComponent("documents.json"))
        try await registry.restore()
        try await registry.upload(SyntheticDump.image(), name: "board.bin")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func tools(ghidra: GhidraBackend? = nil) -> [AgentTool] {
        ServerTools.all(documents: registry, store: directory.appendingPathComponent("store"), ghidra: ghidra)
    }

    private func tool(_ name: String, _ tools: [AgentTool]) throws -> AgentTool {
        try XCTUnwrap(tools.first { $0.name == name })
    }

    /// What the server serves, and what it must not: a tool that acts on a
    /// screen or edits a dump is not here (decision 7).
    func testTheToolListIsTheServersAndNothingElse() async throws {
        let tools = tools()
        let names = tools.map(\.name)
        XCTAssertEqual(names.count, Set(names).count, "two tools of one name")
        for forbidden in ["annotate", "annotations", "remove_annotations", "reveal", "focus", "show",
                          "write", "update_in_parent", "open_panel", "open_code", "open_part",
                          "uefi_select", "uefi_selection", "compare", "reveal_diff", "uefi_fix_checksum",
                          "fit_fix_checksum", "fit_add_microcode", "survey",
                          "open_dump", "close_dump", "copy_to_other_pane",
                          // The next stage, with ME and FIT (decision 15).
                          "region_scan", "microcode_catalogue"] {
            XCTAssertFalse(names.contains(forbidden), "\(forbidden) is in the server's list")
        }
        for required in ["documents", "read", "find_bytes", "uefi_tree", "uefi_node", "uefi_find",
                         "uefi_node_data", "code_query", "code_modules"] {
            XCTAssertTrue(names.contains(required), "\(required) is not in the server's list")
        }
        XCTAssertFalse(names.contains("ghidra_publish"), "no Ghidra role, no Ghidra tools")
        XCTAssertFalse(names.contains("ghidra_create"))
    }

    /// With Ghidra, its review tools are there — one `ghidra_create`, the one by
    /// a node, and the list pins the document rule in its words.
    func testWithGhidraTheReviewToolsAreThere() async throws {
        let tools = tools(ghidra: NoGhidra())
        let names = tools.map(\.name)
        XCTAssertEqual(names.filter { $0 == "ghidra_create" }.count, 1)
        XCTAssertTrue(names.contains("ghidra_publish"))
        // The gaps read is a tool of the review and a read of the bridge: a
        // review starts from it instead of screening the code between bodies by hand.
        XCTAssertTrue(names.contains("ghidra_gaps"))
        XCTAssertTrue(GhidraRoutes.reads.contains("gaps"))
        let gaps = try tool("ghidra_gaps", tools)
        XCTAssertNotNil(gaps.inputSchema["properties"]?["module"])
        XCTAssertTrue(gaps.description.contains("verdict"))
        XCTAssertTrue(names.contains("ghidra_type_uses"))
        XCTAssertTrue(names.contains("ghidra_redecode"))
        XCTAssertTrue(GhidraRoutes.writes.contains("redecode"))
        let type = try tool("ghidra_type", tools)
        XCTAssertNotNil(type.inputSchema["properties"]?["shared"])
        XCTAssertNotNil(type.inputSchema["properties"]?["reason"])
        let open = try tool("ghidra_create", tools)
        XCTAssertNil(open.inputSchema["properties"]?["image"])
        XCTAssertNotNil(open.inputSchema["properties"]?["node"])
        XCTAssertEqual(names.count, Set(names).count)
    }

    /// A reader's tools are all there, and none of them changes an artifact:
    /// what it may write is a report about a tool.
    @MainActor
    func testAReadersToolsChangeNoArtifact() throws {
        let all = tools(ghidra: NoGhidra())
        let reading = ServerTools.reading(of: all, ghidra: NoGhidra())
        XCTAssertEqual(Set(reading.map(\.name)), ServerTools.readingNames)
        XCTAssertEqual(reading.filter { !$0.annotations.readOnly }.map(\.name).sorted(),
                       ["ghidra_issue_confirm", "ghidra_report_issue"])
        for name in reading.map(\.name) { XCTAssertTrue(ServerTools.readingInstructions.contains(name), name) }
    }

    /// A reader names a module by its hash alone: a node, a document or no
    /// module is refused, and no refusal names a dump the server holds.
    func testAReadersQueryReachesNoDump() async throws {
        let query = try tool("code_query", ServerTools.reading(of: tools(ghidra: NoGhidra()), ghidra: NoGhidra()))
        XCTAssertNil(query.inputSchema["properties"]?["node"])
        XCTAssertNil(query.inputSchema["properties"]?["document"])
        for word in ["`node`", "`code_modules`", "a dump"] { XCTAssertFalse(query.description.contains(word), word) }
        try await registry.upload(SyntheticDump.image(), name: "second.bin")
        for arguments: [String: JSONValue] in [[:], ["node": "0"], ["document": "d1", "node": "0"]] {
            do {
                _ = try await query.run(AgentCall(tool: "code_query", arguments: AgentArguments(arguments)))
                XCTFail("\(arguments) was answered")
            } catch {
                XCTAssertFalse("\(error)".contains(".bin"), "\(error)")
            }
        }
    }

    /// Every owner call a Ghidra tool makes is a route of the bridge: the app
    /// relays a tool to the server by its call name, and a name the server's
    /// lists lack is refused there — `ghidra_flow_override`,
    /// `ghidra_function_extend` and a since removed list tool each were, for
    /// every agent connected through the app. The calls are read from the
    /// tools' source, where each is written once.
    func testEveryCallAGhidraToolMakesIsARouteOfTheBridge() async throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("GhidraHost/Sources/GhidraHost")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("GhidraTools") && $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty, sources.path)
        var reads: Set<String> = [], writes: Set<String> = [], previews: Set<String> = []
        func matches(_ pattern: String, _ text: String) throws -> [String] {
            let regex = try NSRegularExpression(pattern: pattern)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
        }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            reads.formUnion(try matches(#"readCall\(module, "([^"\\]*)"#, text))
            reads.formUnion(try matches(#"paged\("ghidra_[a-z_]+", "([^"]+)""#, text))
            writes.formUnion(try matches(#"writeCall\(module, "([^"]+)""#, text))
            writes.formUnion(try matches(#"write\("ghidra_[a-z_]+", "([^"]+)""#, text))
            previews.formUnion(try matches(#"previewCall\(module, "([^"]+)""#, text))
        }
        XCTAssertTrue(reads.contains("functions") && writes.contains("set/signature"), "the scan found the calls")
        for call in reads.sorted() {
            XCTAssertTrue(GhidraRoutes.reads.contains(call), "\(call) is a read no route takes")
        }
        for call in writes.sorted() {
            XCTAssertTrue(GhidraRoutes.writes.contains(call), "\(call) is a write no route takes")
        }
        XCTAssertEqual(previews, ["preview/equate"], "the one preview the route takes")
    }

    /// The keys `documents` answers with, as the plan pins them: no caller
    /// here sees a pane's `slot`, `tab` or `focused`.
    func testDocumentsCarriesTheServersKeys() async throws {
        let answer = try await tool("documents", tools())
            .run(AgentCall(tool: "documents", arguments: AgentArguments([:])))
        guard case .json(.object(let members)) = answer else { return XCTFail("not an object: \(answer)") }
        let entry = try XCTUnwrap(members["documents"]?.arrayValue?.first)
        XCTAssertEqual(entry["id"]?.stringValue, "d1")
        XCTAssertEqual(entry["name"]?.stringValue, "board.bin")
        XCTAssertEqual(entry["size"]?.stringValue, "0x1000")
        XCTAssertEqual(entry["version"], .count(1))
        for absent in ["slot", "focused", "tab", "part_of", "link", "disk"] {
            XCTAssertNil(entry[absent], absent)
        }
        XCTAssertNil(entry["note"], "no note was written")

        try registry.describe("d1", name: "NM-D711 BIOS", note: "Legion 5 Pro, read by CH341A")
        let named = try await tool("documents", tools())
            .run(AgentCall(tool: "documents", arguments: AgentArguments([:])))
        guard case .json(.object(let after)) = named else { return XCTFail("not an object: \(named)") }
        let row = try XCTUnwrap(after["documents"]?.arrayValue?.first)
        XCTAssertEqual(row["name"]?.stringValue, "NM-D711 BIOS")
        XCTAssertEqual(row["note"]?.stringValue, "Legion 5 Pro, read by CH341A")
    }

    /// The tree of the synthetic image, and its bytes, read through the same
    /// answer a query gives.
    func testTheTreeAndTheBytesAnswer() async throws {
        let tools = self.tools()
        let tree = try await tool("uefi_tree", tools)
            .run(AgentCall(tool: "uefi_tree", arguments: AgentArguments(["document": "d1"])))
        guard case .json(.object(let members)) = tree else { return XCTFail("not an object: \(tree)") }
        XCTAssertEqual(members["document"]?.stringValue, "d1")
        XCTAssertEqual(members["image"]?.stringValue, "Volume · FFSv2")
        XCTAssertFalse(members["children"]?.arrayValue?.isEmpty ?? true, "the volume is read: \(tree)")

        let read = try await tool("read", tools).run(AgentCall(
            tool: "read", arguments: AgentArguments(["document": "d1", "offset": "0x0", "length": "16"])))
        guard case .json(.object(let bytes)) = read else { return XCTFail("not an object: \(read)") }
        XCTAssertEqual(bytes["document"]?.stringValue, "d1")
        XCTAssertFalse(bytes["rows"]?.arrayValue?.isEmpty ?? true, "\(read)")
    }

    /// An id outlives a restart: the first question of a server started anew is
    /// about a node inside containers nobody has opened since.
    func testTheTreeOpensTheWayToANodeAfterARestart() async throws {
        let found = try await tool("uefi_find", tools()).run(AgentCall(
            tool: "uefi_find", arguments: AgentArguments(["document": "d1", "type": "Section"])))
        guard case .json(.object(let answer)) = found else { return XCTFail("\(found)") }
        let section = try XCTUnwrap(answer["matches"]?.arrayValue?.first?["id"]?.stringValue, "\(found)")

        registry = DocumentRegistry(uploads: directory.appendingPathComponent("Uploads"),
                                    file: directory.appendingPathComponent("documents.json"))
        try await registry.restore()
        let tree = try await tool("uefi_tree", tools()).run(AgentCall(
            tool: "uefi_tree", arguments: AgentArguments(["document": "d1", "node": .string(section)])))
        guard case .json(.object(let members)) = tree else { return XCTFail("\(tree)") }
        XCTAssertEqual(members["node"]?["id"]?.stringValue, section, "\(tree)")
    }

    /// A search of the stored bytes: ascii, utf16le and hex with `??`, paged
    /// by `after`.
    func testFindBytesSearchesTheSnapshot() async throws {
        let tools = self.tools()
        let ascii = try await tool("find_bytes", tools).run(AgentCall(
            tool: "find_bytes", arguments: AgentArguments(["text": "MZ", "encoding": "ascii", "limit": 1])))
        guard case .json(.object(let asciiMembers)) = ascii else { return XCTFail("\(ascii)") }
        XCTAssertEqual(asciiMembers["total"], .count(1))
        XCTAssertEqual(asciiMembers["matches"]?.arrayValue?.first?["encoding"]?.stringValue, "ascii")

        let wide = try await tool("find_bytes", tools).run(AgentCall(
            tool: "find_bytes", arguments: AgentArguments(["text": "MZ", "encoding": "utf16le"])))
        guard case .json(.object(let wideMembers)) = wide else { return XCTFail("\(wide)") }
        XCTAssertEqual(wideMembers["total"], .count(0), "MZ is not stored wide in the stub image")

        let any = try await tool("find_bytes", tools).run(AgentCall(
            tool: "find_bytes", arguments: AgentArguments(["hex": "4D ?? 00 00"])))
        guard case .json(.object(let anyMembers)) = any else { return XCTFail("\(any)") }
        XCTAssertGreaterThanOrEqual(anyMembers["total"]?.int64Value ?? 0, 1, "\(any)")
    }

    /// The server's `find_bytes` is the app's (`UEFIAgentFind`): a GUID is
    /// its bytes in memory, matches overlap as in the find bar, each says
    /// `where` it is, and `context` previews the bytes around it.
    func testFindBytesIsTheAppsSearch() async throws {
        let find = try tool("find_bytes", tools())
        func run(_ values: [String: JSONValue]) async throws -> [String: JSONValue] {
            let answer = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments(values)))
            guard case .json(.object(let members)) = answer else { throw AgentToolError("not an object: \(answer)") }
            return members
        }
        // The stub image holds runs of zero bytes.
        let zeros = try await run(["hex": "00 00 00 00"])
        let apart = try await run(["hex": "00 00 00 00", "overlapping": false])
        XCTAssertGreaterThan(zeros["total"]?.int64Value ?? 0, apart["total"]?.int64Value ?? 0,
                             "matches overlap unless asked not to")

        let guid = try await run(["guid": "{00000000-0000-0000-0000-000000000000}", "show": "count"])
        let sixteen = Array(repeating: "00", count: 16).joined(separator: " ")
        let bytes = try await run(["hex": .string(sixteen), "show": "count"])
        XCTAssertEqual(guid["total"], bytes["total"], "a GUID is the 16 bytes it is in memory")
        do {
            _ = try await run(["guid": "CDEA2BD3-FC25-4C1C-B97C"])
            XCTFail("half a GUID is refused")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("`guid`"), error.message)
        }
        do {
            _ = try await run(["text": "MZ", "hex": "4D 5A"])
            XCTFail("two patterns are refused")
        } catch let error as AgentToolError {
            XCTAssertEqual(error.message, "Give one of `text`, `hex` and `guid`.")
        }

        let shown = try await run(["text": "MZ", "encoding": "ascii", "context": 2])
        let match = try XCTUnwrap(shown["matches"]?.arrayValue?.first)
        XCTAssertNotNil(match["where"]?.arrayValue, "\(match)")
        XCTAssertEqual(match["preview"]?["before"], .count(2), "\(match)")
        XCTAssertNotNil(shown["range"], "the range searched")
    }

    /// With `node`, the search covers what the UEFI tree holds at and under
    /// it, and each match says where in the tree it is; without it, the
    /// file's own addresses only. What a compressed section decompresses to is
    /// `UEFIContentSearch`'s own tests; this is the wiring over a document.
    func testFindBytesWithANodeSearchesTheTree() async throws {
        let tools = self.tools()
        let find = try tool("find_bytes", tools)
        let answer = try await find.run(AgentCall(
            tool: "find_bytes", arguments: AgentArguments(["document": "d1", "node": "root",
                                                           "text": "MZ", "encoding": "ascii"])))
        guard case .json(.object(let members)) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(members["total"], .count(1))
        XCTAssertEqual(members["node"], "root")
        XCTAssertEqual(members["document"]?.stringValue, "d1")
        XCTAssertEqual(members["searched"]?.stringValue, "0x1000")
        XCTAssertEqual(members["buffers"], .count(0), "nothing compressed in the stub image")
        XCTAssertNil(members["unread"])
        let match = try XCTUnwrap(members["matches"]?.arrayValue?.first)
        XCTAssertEqual(match["start"]?.stringValue, "0x64")
        XCTAssertEqual(match["encoding"]?.stringValue, "ascii")
        XCTAssertEqual(match["node_offset"]?.stringValue, "0x4", "from the PE32 section's first byte, its header")
        XCTAssertEqual(match["body_offset"]?.stringValue, "0x0", "from the section's body")
        XCTAssertNotNil(match["node"], "the node that holds it whole: \(match)")

        let plain = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
            "document": "d1", "text": "MZ", "encoding": "ascii"])))
        guard case .json(.object(let plainMembers)) = plain else { return XCTFail("\(plain)") }
        XCTAssertEqual(plainMembers["total"], .count(1))
        XCTAssertNil(plainMembers["matches"]?.arrayValue?.first?["node"], "no tree in the file's own addresses")

        // The document's offsets are no one range of what the tree holds.
        do {
            _ = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
                "document": "d1", "node": "root", "text": "MZ", "offset": "0x0"])))
            XCTFail("offset with node is refused")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("`node`"), "\(error.message)")
        }
    }

    /// `show` asks for less of the same search, in both scopes.
    func testFindBytesAnswersACountAndACompactRow() async throws {
        let find = try tool("find_bytes", tools())
        func run(_ values: [String: JSONValue]) async throws -> JSONValue {
            let answer = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments(values)))
            guard case .json(let value) = answer else { throw AgentToolError("not json") }
            return value
        }
        for scope: [String: JSONValue] in [["document": "d1"], ["document": "d1", "node": "root"]] {
            let asked = scope.merging(["text": "MZ", "encoding": "ascii"]) { $1 }
            let count = try await run(asked.merging(["show": "count"]) { $1 })
            XCTAssertEqual(count["total"], .count(1))
            XCTAssertEqual(count["matches"]?.arrayValue?.count, 0)
            let compact = try await run(asked.merging(["show": "compact"]) { $1 })
            let row = try XCTUnwrap(compact["matches"]?.arrayValue?.first)
            XCTAssertNil(row["encoding"], "one encoding searched")
            XCTAssertNil(row["volume"])
            if scope["node"] != nil {
                XCTAssertNotNil(row["node"]?.stringValue, "\(row)")
                XCTAssertEqual(row["node_offset"]?.stringValue, "0x4")
            } else {
                XCTAssertEqual(row["start"]?.stringValue, "0x64")
            }
        }
    }

    /// A pattern from a node's bytes finds them where they are. A match's
    /// `node_offset` counts from the node's start, header included: part "all".
    /// Each offset of a match, given to the part it goes with, reads the
    /// match's own bytes; one that reaches into the header has no `body_offset`.
    func testFindBytesOffsetsReadTheMatchInTheirOwnParts() async throws {
        let tools = self.tools()
        let find = try tool("find_bytes", tools)
        let data = try tool("uefi_node_data", tools)
        let first = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
            "document": "d1", "node": "root", "text": "MZ", "encoding": "ascii", "show": "compact"])))
        guard case .json(let found) = first else { return XCTFail("\(first)") }
        let row = try XCTUnwrap(found["matches"]?.arrayValue?.first)
        let node = try XCTUnwrap(row["node"]?.stringValue)
        let places: [(part: String, offset: String)] = [
            ("all", try XCTUnwrap(row["node_offset"]?.stringValue)),
            ("body", try XCTUnwrap(row["body_offset"]?.stringValue))]
        for place in places {
            let read = try await data.run(AgentCall(tool: "uefi_node_data", arguments: AgentArguments([
                "document": "d1", "node": .string(node), "part": .string(place.part),
                "offset": .string(place.offset), "length": "0x2", "format": "ascii"])))
            guard case .json(let bytes) = read else { return XCTFail("\(read)") }
            XCTAssertEqual(bytes["text"]?.stringValue, "MZ", "\(place): \(bytes)")
            let again = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
                "document": "d1", "pattern_node": .string(node), "pattern_part": .string(place.part),
                "pattern_range": .string("\(place.offset)+2")])))
            guard case .json(let matches) = again else { return XCTFail("\(again)") }
            XCTAssertEqual(matches["matches"]?.arrayValue?.first?["start"]?.stringValue, "0x64", "\(place)")
        }

        let across = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
            "document": "d1", "node": "root", "hex": "?? ?? ?? ?? 4D 5A"])))
        guard case .json(let straddling) = across else { return XCTFail("\(across)") }
        let match = try XCTUnwrap(straddling["matches"]?.arrayValue?.first)
        XCTAssertEqual(match["node_offset"]?.stringValue, "0x0", "\(match)")
        XCTAssertNil(match["body_offset"], "it starts in the header: \(match)")
    }

    func testFindBytesTakesItsPatternFromANode() async throws {
        let find = try tool("find_bytes", tools())
        let first = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
            "document": "d1", "node": "root", "text": "MZ", "encoding": "ascii", "show": "compact"])))
        guard case .json(let found) = first else { return XCTFail("\(first)") }
        let row = try XCTUnwrap(found["matches"]?.arrayValue?.first)
        let node = try XCTUnwrap(row["node"]?.stringValue)
        let offset = try XCTUnwrap(row["node_offset"]?.stringValue)
        let answer = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments([
            "document": "d1", "pattern_node": .string(node), "pattern_part": "all",
            "pattern_range": .string("\(offset)+2")])))
        guard case .json(let matches) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(matches["total"], .count(1))
        XCTAssertEqual(matches["matches"]?.arrayValue?.first?["start"]?.stringValue, "0x64")
    }

    /// Paging loses nothing: a match a page stopped before is the next
    /// page's first, and the ASCII and UTF-16LE matches at one address are
    /// two matches, both listed.
    func testFindBytesPagesThroughEveryMatch() async throws {
        var bytes = [UInt8](repeating: 0, count: 64)
        for index in stride(from: 0, to: 64, by: 8) { bytes[index] = 0x41 }
        let id = try await registry.upload(Data(bytes), name: "pattern.bin")
        let find = try tool("find_bytes", tools())

        var seen: [String] = []
        var after: JSONValue?
        var pages = 0
        repeat {
            var arguments: [String: JSONValue] = ["document": .string(id), "text": "A", "limit": 3]
            if let after { arguments["after"] = after }
            let answer = try await find.run(AgentCall(tool: "find_bytes", arguments: AgentArguments(arguments)))
            guard case .json(let value) = answer else { return XCTFail("\(answer)") }
            XCTAssertEqual(value["total"], .count(16), "every A is an ASCII match and a UTF-16LE one")
            seen += (value["matches"]?.arrayValue ?? []).compactMap { match in
                guard let start = match["start"]?.stringValue, let encoding = match["encoding"]?.stringValue else {
                    return nil
                }
                return "\(start) \(encoding)"
            }
            // `JSONValue` takes `nil` as `.null`: the end is said in so many words.
            if let next = value["next"], !next.isNull { after = next } else { after = nil }
            pages += 1
        } while after != nil && pages < 20
        let expected = stride(from: 0, to: 64, by: 8).flatMap { offset in
            ["0x\(String(offset, radix: 16, uppercase: true)) ascii", "0x\(String(offset, radix: 16, uppercase: true)) utf16le"]
        }
        XCTAssertEqual(seen, expected)
    }

    /// No description the server serves sends an agent to what only the app
    /// has: a panel, a part, the focus, a survey, an edit.
    func testNoDescriptionNamesWhatTheServerHasNot() async {
        let forbidden = ["survey", "reveal", "open_part", "annotate", "open_panel", "_fix_checksum", "panel",
                         "focus", "unsaved", "`write`", "open_code", "counterpart", "open_dump",
                         // Not served before the next stage (decision 15).
                         "region_scan", "microcode_catalogue"]
        for tool in tools(ghidra: NoGhidra()) {
            for word in forbidden where tool.description.localizedCaseInsensitiveContains(word) {
                XCTFail("\(tool.name) names \(word)")
            }
        }
        // The instructions say there is no focus, which is the point of saying it.
        let instructions = ServerTools.instructions(ghidra: true)
        for word in forbidden where word != "focus" && instructions.localizedCaseInsensitiveContains(word) {
            XCTFail("the instructions name \(word)")
        }
    }

    /// Every rewording is of a query the server serves, and is what it serves:
    /// a query renamed in the module would otherwise bring the panel's text
    /// back without a word.
    func testEveryRewordingIsServed() async throws {
        let served = Dictionary(uniqueKeysWithValues: tools().map { ($0.name, $0.description) })
        let queries = Set(ServerTools.queries.map(\.name))
        for (name, text) in ServerToolText.overrides {
            XCTAssertTrue(queries.contains(name), "\(name) is reworded but is no query of the module")
            XCTAssertEqual(served[name], text, "\(name) is not served in the server's words")
        }
    }

    /// The socket the local MCP is served on: a client connects, asks for the
    /// tools, calls one, and is answered.
    func testAClientReachesTheToolsOverTheSocket() async throws {
        // `sun_path` holds 104 bytes: a socket in /tmp, not under the test folder.
        let socket = MCPSocket(path: "/tmp/br-\(UUID().uuidString.prefix(8)).sock",
                               server: AgentServer(info: AgentServerInfo(name: "byteripper-server", version: "1"),
                                                   instructions: ServerTools.instructions(ghidra: false),
                                                   tools: tools(),
                                                   limits: .init(maxLineBytes: 1 << 20, maxAnswerBytes: 96 << 10)))
        try socket.start()
        defer { socket.stop() }

        let fd = try UnixSocket.connect(to: socket.path)
        defer { POSIX.close(fd) }
        let listed = try await Self.ask(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8), at: fd)
        XCTAssertTrue(listed.contains("\"tools\""), listed)
        XCTAssertTrue(listed.contains("uefi_tree"), listed)

        let call = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"documents","arguments":{}}}"#.utf8)
        let answered = try await Self.ask(call, at: fd)
        XCTAssertTrue(answered.contains("board.bin"), answered)
        // The row is touched on the main actor, after the answer was written.
        for _ in 0..<50 where socket.activity.rows.first?.calls != 1 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(socket.activity.rows.first?.calls, 1, "the connection is a row the console shows")
    }

    /// Sends one message and reads one answer, giving up after a few seconds
    /// so a broken socket fails the test rather than hanging it.
    private static func ask(_ message: Data, at fd: Int32, timeout: TimeInterval = 5) async throws -> String {
        var line = message
        line.append(0x0A)
        XCTAssertTrue(UnixSocket.writeAll(fd, line))
        // A socket hands over what has arrived, not what was sent: the answer
        // is read until one whole line parses.
        var data = Data()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let chunk = await withTaskGroup(of: Data?.self) { group in
                group.addTask { UnixSocket.readSome(fd) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let chunk else { break }
            data.append(chunk)
            if data.last == 0x0A, (try? JSONValue.parse(data.dropLast())) != nil {
                return String(decoding: data, as: UTF8.self)
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The relay mode starts none of the roles: it copies bytes, and with no
    /// server to copy to it answers every request with the reason.
    func testTheRelayModeStartsNoRole() async throws {
        // `--no-config` throughout: what is tested is the code's, not this Mac's
        // ~/.byteripper-server.json.
        guard case .relay(let path) = try ServerCommand.parse(["relay", "--no-config", "--mcp-socket", "/tmp/x.sock"]) else {
            return XCTFail("not a relay")
        }
        XCTAssertEqual(path, "/tmp/x.sock")
        guard case .relay(let fallback) = try ServerCommand.parse(["relay", "--no-config"]) else { return XCTFail() }
        XCTAssertEqual(fallback, ServerPaths.defaultSocket.path)
    }

    /// With no server, the relay still answers the tool list (`RelayStandIn`).
    func testTheRelayAnswersWhenNothingListens() async throws {
        var input: [Int32] = [-1, -1]
        var output: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&input), 0)
        XCTAssertEqual(pipe(&output), 0)
        defer {
            POSIX.close(input[0])
            POSIX.close(output[0])
        }
        let request = Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#.utf8) + Data("\n".utf8)
        _ = request.withUnsafeBytes { POSIX.write(input[1], $0.baseAddress, $0.count) }
        POSIX.close(input[1])
        let code = ServerRelay.run(path: "/tmp/no-server-\(UUID().uuidString).sock",
                                   input: input[0], output: output[1])
        POSIX.close(output[1])
        XCTAssertEqual(code, 1)
        let answer = String(decoding: UnixSocket.readSome(output[0]) ?? Data(), as: UTF8.self)
        // The stand-in answers the list itself, with no tools, and the code
        // says no server was ever reached; the words go to standard error.
        XCTAssertTrue(answer.contains("\"id\":7"), answer)
        XCTAssertTrue(answer.contains("\"tools\":[]"), answer)
    }
}

/// A Ghidra that answers nothing: the list is what is under test.
private struct NoGhidra: GhidraBackendWithoutServer {
    func listModules() async throws -> Data { Data() }
    func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data { Data() }
    func openModule(_ module: SHA256Digest) async throws -> Data { Data() }
    func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data { Data() }
    func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data { Data() }
    func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data { Data() }
    func publishModule(_ module: SHA256Digest, by: String, options: GhidraHost.PublishOptions) async throws -> Data { Data() }
    func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data { Data() }
    func takeModule(_ module: SHA256Digest) async throws -> Data { Data() }
    func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data { Data() }
    func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data { Data() }
}
