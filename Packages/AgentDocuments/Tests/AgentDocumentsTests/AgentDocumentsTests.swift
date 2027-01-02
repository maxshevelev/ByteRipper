import AgentKit
@testable import CodeAnalysis
import Foundation
import GhidraHost
import ToolModuleCore
import UEFIImage
import XCTest
@testable import AgentDocuments

/// The rule that says which document a call means on a host with no focus,
/// and a tool-module's query run on the document it names
/// (`Design/SERVER_HEADLESS_PLAN.md` §4.1).
@MainActor
final class AgentDocumentsTests: XCTestCase {
    func testAnIdNamesItsDocumentAndAnUnknownOneIsRefused() async throws {
        let set = Documents([Document("d1", "a.bin"), Document("d3", "b.bin")])
        XCTAssertEqual(try set.resolve("d3").id, "d3")
        XCTAssertThrowsError(try set.resolve("d2")) { error in
            XCTAssertEqual((error as? AgentToolError)?.message,
                           "No open document has the id d2. Call `documents` for the ones that are open.")
        }
    }

    func testOneOpenIsImpliedSeveralMustBeNamedNoneIsTheHostsToSay() async throws {
        XCTAssertEqual(try Documents([Document("d1", "a.bin")]).resolve(nil).id, "d1")
        XCTAssertThrowsError(try Documents([Document("d1", "a.bin"), Document("d2", "b.bin")]).resolve(nil)) { error in
            let message = (error as? AgentToolError)?.message ?? ""
            XCTAssertTrue(message.contains("a.bin (d1), b.bin (d2)"), message)
            XCTAssertTrue(message.contains("`document`"), message)
        }
        XCTAssertThrowsError(try Documents([]).resolve(nil)) { error in
            XCTAssertEqual((error as? AgentToolError)?.message, "Nothing is open here.")
        }
    }

    /// The adapter adds `document`, runs the query on the named document's
    /// host, and says in the answer which document it was — with `disk`
    /// beside it when the file is no longer the one read.
    func testAQueryRunsOnTheDocumentItNamesAndSaysWhichAndItsMark() async throws {
        let set = Documents([Document("d1", "a.bin"), Document("d2", "b.bin", disk: "changed")])
        let query = ToolAgentQuery(name: "file_name", title: "The file's name", description: "Says the name.") { host, _ in
            .json(["name": .string(host.fileName)])
        }
        let tool = ToolQueryTools.tool(for: query, documents: set, document: "Which one.")
        XCTAssertEqual(tool.inputSchema["properties"]?["document"]?["description"]?.stringValue, "Which one.")

        let first = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(["document": "d1"])))
        XCTAssertEqual(first, .json(["name": "a.bin", "document": "d1"]))
        let second = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(["document": "d2"])))
        XCTAssertEqual(second, .json(["name": "b.bin", "document": "d2", "disk": "changed"]))
        do {
            _ = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments([:])))
            XCTFail("two open and none named")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("Several documents are open"), error.message)
        }
    }

    /// What a host wraps around the run sees the resolved document and the
    /// query's answer; the stamp comes after it.
    func testAHostWrapsTheRun() async throws {
        let set = Documents([Document("d1", "a.bin")])
        let query = ToolAgentQuery(name: "file_name", title: "t", description: "d") { host, _ in
            .json(["name": .string(host.fileName)])
        }
        let tool = ToolQueryTools.tool(for: query, documents: set, document: "Which one.") { document, body in
            guard case .json(.object(var members)) = try await body() else { return .text("?") }
            members["wrapped"] = .string(document.named)
            return .json(.object(members))
        }
        let answer = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments([:])))
        XCTAssertEqual(answer, .json(["name": "a.bin", "wrapped": "a.bin (d1)", "document": "d1"]))
    }

    /// A module is named after its FFS file, even when the image sits in a
    /// compressed section: FatPei came out as `LZMA-section`.
    @MainActor
    func testAModuleIsNamedAfterItsFileThroughACompressedSection() async {
        let image = UEFINode(kind: .section, subtype: 0x10, name: "PE32 image", header: 0..<4, body: 4..<64)
        let lzma = UEFINode(kind: .section, subtype: 0x02, name: "LZMA section", header: 0..<24, body: 24..<200)
        let ui = UEFINode(kind: .section, subtype: 0x15, name: "FatPei", header: 0..<4, body: 4..<20)
        var file = UEFINode(kind: .file, name: "961578FE-B6B7-44C3-AF35-6BC705CD2B1F", header: 0..<24, body: 24..<300)
        file.children = [lzma, ui]
        XCTAssertEqual(GhidraNodeOpen.moduleName(of: image, above: [lzma, file]), "FatPei")
        var bare = file
        bare.children = [lzma]
        XCTAssertEqual(GhidraNodeOpen.moduleName(of: image, above: [lzma, bare]),
                       "961578FE-B6B7-44C3-AF35-6BC705CD2B1F", "no UI section: the file's own name")
    }

    /// One `ghidra_create` in the list, and it is the one by a node.
    func testGhidraOpenIsReplacedNotAdded() async {
        let tools = GhidraNodeOpen.tools(backend: NoGhidra(), documents: Documents([]),
                                         description: "Opens by node.", document: "The dump.")
        let names = tools.map(\.name)
        XCTAssertEqual(names.count, Set(names).count, "two tools of one name")
        let open = tools.first { $0.name == "ghidra_create" }
        XCTAssertEqual(open?.description, "Opens by node.")
        XCTAssertNotNil(open?.inputSchema["properties"]?["node"])
        XCTAssertNil(open?.inputSchema["properties"]?["image"])
    }

    /// An EC firmware image is a module image too: a node holding one is
    /// taken (`GhidraNodeOpen.image` checks with `TEImageSignature`), named by
    /// its version string, and `ghidra_create` by image opens it under the
    /// normalised identity. `GHIDRA_EC_MODULE` names the image; skipped without.
    func testAnECImageIsAModuleImage() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertTrue(TEImageSignature.isImage(image))
        XCTAssertFalse(TEImageSignature.isImage(Data(repeating: 0xFF, count: 0x200)))
        XCTAssertEqual(GhidraHost.ecModuleName(image), "ITE8380-EC-V0.00")

        let backend = RecordingGhidra()
        let tool = try XCTUnwrap(GhidraTools.tools(backend: backend, includeOpenByImage: true)
            .first { $0.name == "ghidra_create" })
        _ = try await tool.run(AgentCall(tool: "ghidra_create", arguments: AgentArguments(
            ["image_base64": .string(image.base64EncodedString())])))
        XCTAssertEqual(backend.opened.map(\.name), ["ITE8380-EC-V0.00"])
        XCTAssertEqual(backend.opened.first?.image, image)
        XCTAssertEqual(GhidraHost.moduleDigest(of: image).hex,
                       "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39")
    }
}

/// A backend that keeps what it was asked to open.
private final class RecordingGhidra: GhidraBackendWithoutServer, @unchecked Sendable {
    var opened: [(image: Data, name: String)] = []
    func listModules() async throws -> Data { Data() }
    func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data {
        opened.append((image, name))
        return Data("{}".utf8)
    }
    func openModule(_ module: SHA256Digest) async throws -> Data { Data("{}".utf8) }
    func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data { Data("{}".utf8) }
    func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data { Data() }
    func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data { Data() }
    func publishModule(_ module: SHA256Digest, by: String, options: GhidraHost.PublishOptions) async throws -> Data { Data() }
    func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data { Data() }
    func takeModule(_ module: SHA256Digest) async throws -> Data { Data() }
    func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data { Data() }
    func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data { Data() }
}

/// `CodeReadings` on its own: a module's analysis read from the store with no
/// dump and no panel, and the refusals a host's words make
/// (`Design/SERVER_HEADLESS_PLAN.md` §4.1) — the same code `byteripper-server`
/// serves, so it is tested where both can run it.
@MainActor
final class CodeReadingsTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodeReadingsTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let recipe = AnalysisRecipe(id: "code-v4-ghidra-12.1.2", exporter: 4, ghidra: "12.1.2",
                                        script: "ExportCode.java")

    private var module: ModuleIdentity {
        let bytes = Data("module".utf8)
        return ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "CpuPei", kind: "TE",
                              language: "x86:LE:32:default", imageBase: "0x0")
    }

    private static let artifact = """
        {"script_version": 4, "ghidra": "12.1.2", "functions": [
          {"entry": "0x1000", "name": "entry", "size": 1, "signature": "void entry(void)",
           "c": "void entry(void)\\n{\\n  return;\\n}\\n",
           "instructions": [{"address": "0x1000", "text": "RET"}]}
        ], "strings": [], "post_codes": [], "status_code_calls": []}
        """

    private func readings(_ documents: [Document] = []) -> CodeReadings {
        CodeReadings(
            documents: Documents(documents),
            wording: .init(query: "q", modules: "m",
                           queryDocument: "The dump.", modulesDocument: "The dump.",
                           missingNode: { "\($0) is not a Code panel." }),
            store: { self.directory },
            catalogue: { .empty })
    }

    /// The GUID registry is read from the store: a list narrowed by name,
    /// kind and source, and one GUID in any spelling with its citations.
    func testTheGUIDRegistryIsReadFromTheStore() async throws {
        let store = try ContentStore(root: directory)
        let module = SHA256Digest(data: Data("ChipsetSvcPei".utf8))
        _ = try store.offerGuids([
            GuidOffer(guid: "F894643D-C449-42D1-8EA8-85BDD8C65BDE", name: "gEfiPeiMemoryDiscoveredPpiGuid", kind: .ppi,
                      source: .edk2(tag: "edk2-stable202608", file: "MdePkg/MdePkg.dec:512")),
            GuidOffer(guid: "9C98130A-8921-45EB-86F3-16041C6BB7AD", name: "gAmdFactoryResetPpiGuid", kind: .ppi,
                      source: .review(module: module, address: "0x100"))
        ], by: "seed")
        let tool = try XCTUnwrap(readings().tools().first { $0.name == "guid_registry" })
        guard case .json(.object(let all)) = try await tool.run(AgentCall(tool: "guid_registry", arguments: AgentArguments([:]))),
              case .array(let rows)? = all["entries"] else { return XCTFail("no entries") }
        XCTAssertEqual(rows.compactMap { $0.objectValue?["name"] }, ["gAmdFactoryResetPpiGuid", "gEfiPeiMemoryDiscoveredPpiGuid"])
        guard case .json(.object(let edk2)) = try await tool.run(AgentCall(tool: "guid_registry", arguments: AgentArguments([
            "source": "edk2"]))) else { return XCTFail() }
        XCTAssertEqual(edk2["total"], .int(1))
        guard case .json(.object(let byStart)) = try await tool.run(AgentCall(tool: "guid_registry", arguments: AgentArguments([
            "search": "9c98"]))) else { return XCTFail() }
        XCTAssertEqual(byStart["total"], .int(1))
        guard case .json(.object(let one)) = try await tool.run(AgentCall(tool: "guid_registry", arguments: AgentArguments([
            "guid": "{9c98130a-8921-45eb-86f3-16041c6bb7ad}"]))) else { return XCTFail() }
        XCTAssertEqual(one["name"], "gAmdFactoryResetPpiGuid")
        XCTAssertEqual(one["guid"], "9C98130A-8921-45EB-86F3-16041C6BB7AD")
        XCTAssertEqual(one["citations"]?.arrayValue?.count, 1)
    }

    /// The register registry is read from the store: a list narrowed by
    /// kind, status, block, name and version, and one entry by address or
    /// interrupt number with its history.
    func testTheRegisterRegistryIsReadFromTheStore() async throws {
        let store = try ContentStore(root: directory)
        let module = SHA256Digest(data: Data("ItEcNmD562".utf8))
        func offer(_ offer: ECRegisterOffer) throws { _ = try store.offerRegister(chip: "it8227e", offer, by: "test") }
        try offer(ECRegisterOffer(kind: .register, number: 0xF01C00, name: "SMB_4P7USL", width: 1, block: "SMB",
                                  status: .unverified))
        try offer(ECRegisterOffer(kind: .register, number: 0xF01C00, name: "SMB_HOSTA_A", width: 1, block: "SMB",
                                  status: .firmware, evidence: ECRegisterEvidence(module: module, addresses: ["0x3C5A"])))
        try offer(ECRegisterOffer(kind: .register, number: 0xF01020, name: "SMFI_SMECCS", width: 1, block: "SMFI",
                                  status: .unverified))
        try offer(ECRegisterOffer(kind: .irq, number: 160, name: "SMB_E", status: .guess,
                                  evidence: ECRegisterEvidence(text: "IER20 bit 0")))
        let tool = try XCTUnwrap(readings().tools().first { $0.name == "register_registry" })
        func run(_ arguments: [String: JSONValue]) async throws -> [String: JSONValue] {
            guard case .json(.object(let answer)) = try await tool.run(
                AgentCall(tool: "register_registry", arguments: AgentArguments(arguments))) else {
                XCTFail("no object"); return [:]
            }
            return answer
        }
        let all = try await run([:])
        XCTAssertEqual(all["stamp"], "it8227e@4")
        XCTAssertEqual(all["total"], .int(3))
        XCTAssertEqual(all["entries"]?.arrayValue?.compactMap { $0.objectValue?["name"] },
                       ["SMFI_SMECCS", "SMB_HOSTA_A", "SMB_E"])
        let irqs = try await run(["kind": "irq"])["total"]
        XCTAssertEqual(irqs, .int(1))
        let unverified = try await run(["status": "unverified"])["total"]
        XCTAssertEqual(unverified, .int(1))
        let smb = try await run(["block": "smb"])["total"]
        XCTAssertEqual(smb, .int(1))
        let hosta = try await run(["search": "hosta"])["total"]
        XCTAssertEqual(hosta, .int(1))
        let recent = try await run(["since_version": 3])["total"]
        XCTAssertEqual(recent, .int(2))

        let one = try await run(["address": "0xf01c00"])
        XCTAssertEqual(one["key"], "0x00F01C00")
        XCTAssertEqual(one["current"]?.objectValue?["name"], "SMB_HOSTA_A")
        XCTAssertEqual(one["current"]?.objectValue?["changed_in"], .int(2))
        XCTAssertEqual(one["history"]?.arrayValue?.first?.objectValue?["name"], "SMB_4P7USL")
        XCTAssertEqual(one["history"]?.arrayValue?.first?.objectValue?["replaced_in"], .int(2))
        let irqStatus = try await run(["irq": 160])["current"]?.objectValue?["status"]
        XCTAssertEqual(irqStatus, "guess")

        do {
            _ = try await run(["address": "0xF01C01"])
            XCTFail("an address the registry does not hold is refused")
        } catch {}
        do {
            _ = try await run(["chip": "it9999"])
            XCTFail("an unknown chip is refused")
        } catch {}
    }

    private func query(_ readings: CodeReadings) throws -> AgentTool {
        try XCTUnwrap(readings.tools().first { $0.name == "code_query" })
    }

    func testAQueryByModuleReadsTheStoreWithNoDump() async throws {
        try ContentStore(root: directory).putAnalysis(module: module, recipe: recipe,
                                                      artifact: Data(Self.artifact.utf8))
        let tool = try query(readings())
        let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("functions")])))
        guard case .json(.object(let members)) = answer else { return XCTFail("not an object: \(answer)") }
        let found = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("c"), "search": .string("RETURN"), "limit": .int(1)])))
        guard case .json(.object(let search)) = found else { return XCTFail("not an object: \(found)") }
        XCTAssertEqual(search["matches"]?.arrayValue?.count, 1, "\(search)")
        XCTAssertEqual(search["functions_matched"], search["total"], "\(search)")
        XCTAssertEqual(members["module"]?.stringValue, "CpuPei")
        XCTAssertEqual(members["sha256"]?.stringValue, module.sha256.hex)
        XCTAssertEqual(members["recipe"]?.stringValue, recipe.id)
        XCTAssertEqual(members["functions"]?.arrayValue?.first?["name"]?.stringValue, "entry")
        XCTAssertNil(members["document"], "no document was named")
        XCTAssertNil(members["disk"])
    }

    /// Where a name is defined and used, and the nodes, from the code index
    /// the store makes: no function's code is read for it.
    func testUsagesDefinitionAndNodesComeFromTheCodeIndex() async throws {
        func function(_ entry: String, _ name: String, _ c: String, _ words: [(String, String, String?)]) -> [String: Any] {
            let text = c as NSString
            var spans: [[Any]] = []
            for (word, kind, target) in words {
                var at = 0
                while true {
                    let r = text.range(of: word, options: [], range: NSRange(location: at, length: text.length - at))
                    guard r.location != NSNotFound else { break }
                    spans.append(target.map { [r.location, r.length, kind, $0] } ?? [r.location, r.length, kind])
                    at = r.location + r.length
                }
            }
            return ["entry": entry, "name": name, "c": c, "c_spans": spans,
                    "instructions": [["address": entry, "bytes": "C3", "text": "RET"]]]
        }
        let entry = function("0x1000", "Start", "void Start(void)\n{\n  Helper();\n  gCount = 1;\n}\n",
                             [("Start", "function", "0x1000"), ("Helper", "function", "0x2000"),
                              ("gCount", "global", "0x8000")])
        let helper = function("0x2000", "Helper", "void Helper(void)\n{\n  gCount = gCount + 1;\n}\n",
                              [("Helper", "function", "0x2000"), ("gCount", "global", "0x8000")])
        let document: [String: Any] = [
            "script_version": 13, "ghidra": "12.1.2", "functions": [entry, helper],
            "blocks": [["name": "text", "start": "0x1000", "end": "0x3000", "executable": true, "initialized": true],
                       ["name": "ram", "start": "0x8000", "end": "0x9000", "executable": false, "initialized": false]],
            "symbols": [["address": "0x8000", "name": "gCount", "type": "UINT32", "source": "USER_DEFINED"]],
            "strings": [], "post_codes": [], "status_code_calls": [],
            // A library's type the module wrote, and one it only holds (§16.1 L4).
            "types": [["name": "CORE_RECORD", "path": "/CORE_RECORD", "kind": "struct", "size": 4, "shared": true,
                       "library": "edk2", "written": true,
                       "c": "typedef struct _CORE_RECORD {\n    UINT32 Size; // bytes\n} CORE_RECORD;"],
                      ["name": "HELD_RECORD", "path": "/HELD_RECORD", "kind": "struct", "size": 4, "shared": true,
                       "library": "edk2", "c": "typedef struct _HELD_RECORD {\n    UINT32 Size;\n} HELD_RECORD;"]]]
        try ContentStore(root: directory).putAnalysis(module: module, recipe: recipe,
                                                      artifact: try JSONSerialization.data(withJSONObject: document))
        let tool = try query(readings())
        func ask(_ values: [String: JSONValue]) async throws -> [String: JSONValue] {
            var arguments = values
            arguments["module"] = .string(module.sha256.hex)
            let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments(arguments)))
            guard case .json(.object(let members)) = answer else { throw AgentToolError("not an object: \(answer)") }
            return members
        }

        let calls = try await ask(["what": "usages", "name": "Helper"])
        XCTAssertEqual(calls["name"]?.stringValue, "Helper")
        XCTAssertEqual(calls["counts"]?["called_by"], .int(1))
        XCTAssertEqual(calls["counts"]?["defined"], .int(1))
        let called = try XCTUnwrap(calls["usages"]?.arrayValue?.first { $0["kind"]?.stringValue == "called_by" })
        XCTAssertEqual(called["function"]?["name"]?.stringValue, "Start")
        XCTAssertEqual(called["line"], .int(3))
        XCTAssertEqual(called["text"]?.stringValue, "Helper();")

        let writes = try await ask(["what": "usages", "name": "gCount"])
        XCTAssertEqual(writes["counts"]?["written_by"], .int(2))
        XCTAssertEqual(writes["counts"]?["read_by"], .int(1))

        let defined = try await ask(["what": "definition", "name": "0x2000"])
        XCTAssertEqual(defined["definitions"]?.arrayValue?.first?["function"]?["entry"]?.stringValue, "0x2000")

        let nodes = try await ask(["what": "nodes"])
        let variable = try XCTUnwrap(nodes["nodes"]?.arrayValue?.first { $0["kind"]?.stringValue == "variable" })
        let named = try XCTUnwrap(variable["name"]?.stringValue)
        let one = try await ask(["what": "nodes", "name": .string(named)])
        XCTAssertTrue(one["c"]?.stringValue?.contains("gCount") == true, "\(one)")
        // A library's type says whose it is; the one its module wrote keeps
        // the level it counts for, the other is the library's.
        let types = nodes["nodes"]?.arrayValue ?? []
        let written = try XCTUnwrap(types.first { $0["name"]?.stringValue == "CORE_RECORD" }, "\(nodes)")
        XCTAssertEqual(written["library"]?.stringValue, "edk2")
        XCTAssertEqual(written["written"], .bool(true))
        let held = try XCTUnwrap(types.first { $0["name"]?.stringValue == "HELD_RECORD" }, "\(nodes)")
        XCTAssertEqual(held["library"]?.stringValue, "edk2")
        XCTAssertEqual(held["level"]?.stringValue, "library")
        XCTAssertNil(held["written"])

        do {
            _ = try await ask(["what": "usages", "name": "Nobody"])
            XCTFail("a name nothing holds is refused")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("Nobody"), error.message)
        }
        do {
            _ = try await ask(["what": "usages"])
            XCTFail("`name` is required")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("`name`"), error.message)
        }
    }

    /// The sweep before a review closes is one call: a pattern's alternatives
    /// counted per function, each with its first line.
    func testAPatternSummaryCountsEachAlternativePerFunction() async throws {
        let artifact = """
            {"script_version": 4, "ghidra": "12.1.2", "functions": [
              {"entry": "0x1000", "name": "entry", "size": 1, "signature": "void entry(void)",
               "c": "void entry(void)\\n{\\n  undefined4 uVar1;\\n  uVar1 = 0;\\nLAB_00001010:\\n  return;\\n}\\n",
               "instructions": [{"address": "0x1000", "text": "RET"}]},
              {"entry": "0x2000", "name": "Done", "size": 1, "signature": "void Done(void)",
               "c": "void Done(void)\\n{\\n  return;\\n}\\n",
               "instructions": [{"address": "0x2000", "text": "RET"}]}
            ], "strings": [], "post_codes": [], "status_code_calls": []}
            """
        try ContentStore(root: directory).putAnalysis(module: module, recipe: recipe, artifact: Data(artifact.utf8))
        let tool = try query(readings())
        let found = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("c"),
            "pattern": .string(#"undefined|LAB_|[ui]Var\d"#), "summary": .bool(true)])))
        guard case .json(.object(let answer)) = found else { return XCTFail("not an object: \(found)") }
        let rows = try XCTUnwrap(answer["functions"]?.arrayValue, "\(answer)")
        XCTAssertEqual(rows.map { $0["entry"]?.stringValue }, ["0x1000"])
        let patterns = try XCTUnwrap(rows.first?["patterns"]?.objectValue)
        XCTAssertEqual(patterns["undefined"]?["count"], .int(1))
        XCTAssertEqual(patterns["LAB_"]?["line"], .int(5))
        XCTAssertEqual(patterns[#"[ui]Var\d"#]?["count"], .int(2))
        XCTAssertEqual(patterns[#"[ui]Var\d"#]?["text"]?.stringValue, "undefined4 uVar1;")

        // Lines, without `summary`.
        let lines = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("c"), "pattern": .string("lab_")])))
        guard case .json(.object(let listed)) = lines else { return XCTFail("not an object: \(lines)") }
        XCTAssertEqual(listed["matches"]?.arrayValue?.first?["line"], .int(5), "\(listed)")

        // A regular expression given as `search` is text, and finds nothing:
        // the answer says so and names `pattern`, rather than reading as a
        // module with nothing left to name.
        let literal = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("c"),
            "search": .string(#"LAB_|[ui]Var\d"#)])))
        guard case .json(.object(let asText)) = literal else { return XCTFail("not an object: \(literal)") }
        XCTAssertEqual(asText["total"], .int(0), "\(asText)")
        XCTAssertTrue(asText["note"]?.stringValue?.contains("`pattern`") ?? false, "\(asText)")
        // Text that finds something, or holds no sign of a pattern, needs no note.
        let plain = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("c"), "search": .string("nothing here")])))
        guard case .json(.object(let none)) = plain else { return XCTFail("not an object: \(plain)") }
        XCTAssertNil(none["note"], "\(none)")

        // Where a pattern does nothing, it is refused.
        do {
            _ = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
                "module": .string(module.sha256.hex), "what": .string("functions"), "pattern": .string("x")])))
            XCTFail("a pattern outside the C is refused")
        } catch {}
    }

    /// A function longer than one page is read to its end, page by page.
    func testALongFunctionsInstructionsAreReadToTheEnd() async throws {
        let lines = (0..<1200).map { #"{"address": "0x\#(String(0x1000 + $0, radix: 16))", "text": "NOP"}"# }
        let artifact = """
            {"script_version": 4, "ghidra": "12.1.2", "functions": [
              {"entry": "0x1000", "name": "entry", "size": 1200, "signature": "void entry(void)",
               "instructions": [\(lines.joined(separator: ","))]}
            ], "strings": [], "post_codes": [], "status_code_calls": []}
            """
        try ContentStore(root: directory).putAnalysis(module: module, recipe: recipe, artifact: Data(artifact.utf8))
        let tool = try query(readings())
        var seen: [String] = []
        var after: String?
        repeat {
            var values: [String: JSONValue] = ["module": .string(module.sha256.hex), "what": "instructions",
                                               "function": "entry", "limit": .int(500)]
            if let after { values["after"] = .string(after) }
            let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments(values)))
            guard case .json(let page) = answer else { return XCTFail("not json: \(answer)") }
            XCTAssertEqual(page["total"], .int(1200))
            XCTAssertLessThanOrEqual(page["instructions"]?.arrayValue?.count ?? 0, 500)
            seen += page["instructions"]?.arrayValue?.compactMap { $0["address"]?.stringValue } ?? []
            after = page["next"]?.stringValue
        } while after != nil
        XCTAssertEqual(seen.count, 1200)
        XCTAssertEqual(Set(seen).count, 1200)
    }

    /// `code_query`'s library block: how many links the module holds, of whose
    /// library, and how many entries came from it.
    func testTheLibrarySummaryCountsTheRegistry() async throws {
        let store = try ContentStore(root: directory)
        let body1 = LibraryBody(size: 0x10, full: "1111111111111111", specific: "aaaaaaaaaaaaaaaa")
        let body2 = LibraryBody(size: 0x20, full: "2222222222222222", specific: "bbbbbbbbbbbbbbbb")
        func proposal(_ name: String, _ body: LibraryBody, _ kind: String, _ plate: String,
                      base: Int? = nil) throws -> LibraryProposal {
            let entry = try JSONSerialization.data(withJSONObject: ["name": name, "kind": kind, "plate": plate],
                                                   options: .sortedKeys)
            return LibraryProposal(body: body, name: name, kind: kind, address: "0x1000", entry: entry,
                                   basedOn: base == nil ? nil : body.key, base: base)
        }
        let artifact = """
            {"script_version": 10, "ghidra": "12.1.2", "functions": [
              {"entry": "0x1000", "body": "\(body1.key)",
               "instructions": [{"address": "0x1000", "bytes": "C3", "text": "RET"}]},
              {"entry": "0x1020", "body": "\(body2.key)",
               "instructions": [{"address": "0x1020", "bytes": "C3", "text": "RET"}]},
              {"entry": "0x1040", "name": "AsmWriteTr",
               "instructions": [{"address": "0x1040", "text": "RET"}]},
              {"entry": "0x1060", "name": "OwnFull", "signature": "void OwnFull(void)", "review_level": "full",
               "c": "void OwnFull(void) {}",
               "instructions": [{"address": "0x1060", "text": "RET"}]},
              {"entry": "0x1080", "name": "OwnPartly", "signature": "undefined8 OwnPartly(void)",
               "review_level": "partial", "review_gaps": ["plate", "locals"],
               "instructions": [{"address": "0x1080", "text": "RET"}]}
            ]}
            """
        try store.putCodedEntries(module: module.sha256, rev: 1, by: "agent", proposals: [
            try proposal("SetMem", body1, "edk2", "v1"),
            try proposal("LibAmdIoWrite", body2, "amd", "v1")
        ], artifact: Data(artifact.utf8))
        // The second entry moves on: the module's mark is a version behind.
        try store.putCodedEntries(module: module.sha256, rev: 2, by: "agent", proposals: [
            try proposal("LibAmdIoWrite", body2, "amd", "v2", base: 1)
        ], take: .these([body2.key: "the second version"]))
        try store.putAnalysis(module: module, recipe: recipe, artifact: Data(artifact.utf8))

        let tool = try query(readings())
        let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("functions")])))
        guard case .json(.object(let body)) = answer,
              let library = body["library"]?.objectValue else { return XCTFail("no library block: \(answer)") }
        let levels = try XCTUnwrap(body["review_levels"]?.objectValue)
        XCTAssertEqual(levels["full"], .int(1))
        XCTAssertEqual(levels["partial"], .int(1))
        XCTAssertEqual(levels["decompiled"], .int(0))
        XCTAssertEqual(levels["library"], .int(2), "a link reads as its entry")
        XCTAssertEqual(levels["no_body"], .int(0))
        XCTAssertEqual(levels["unrecorded"], .int(1))
        let partial = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("functions"), "level": .string("partial")])))
        guard case .json(.object(let only)) = partial else { return XCTFail("not an object: \(partial)") }
        XCTAssertEqual(only["total"], .int(1))
        XCTAssertEqual(only["functions"]?.arrayValue?.first?["name"]?.stringValue, "OwnPartly")
        XCTAssertEqual(only["review_levels"]?.objectValue?["full"], .int(1), "the counts stay whole")
        XCTAssertEqual(library["edk2"], .int(1))
        XCTAssertEqual(library["amd"], .int(1))
        XCTAssertEqual(library["intel"], .int(0))
        XCTAssertEqual(library["links"], .int(2))
        XCTAssertEqual(library["installed"], .int(2), "both entries came from this module")
        for gone in ["with_entry", "entry", "conflict", "edited", "differs", "below_bar"] {
            XCTAssertNil(library[gone], gone)
        }
    }

    /// What an old file says of a function does not make it a library function:
    /// with no link it is the module's, and the library block counts none.
    func testAnOldTagCountsAsNothing() async throws {
        let artifact = """
            {"script_version": 9, "ghidra": "12.1.2", "functions": [
              {"entry": "0x1020", "name": "SetJump", "signature": "undefined8 SetJump(void)",
               "library_kind": "edk2", "review_level": "library", "review_gaps": ["locals"],
               "instructions": [{"address": "0x1020", "text": "RET"}]}
            ]}
            """
        try ContentStore(root: directory).putAnalysis(module: module, recipe: recipe,
                                                      artifact: Data(artifact.utf8))
        let tool = try query(readings())
        let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("functions")])))
        guard case .json(.object(let body)) = answer,
              let library = body["library"]?.objectValue,
              let row = body["functions"]?.arrayValue?.first else { return XCTFail("no library block: \(answer)") }
        XCTAssertEqual(library["links"], .int(0))
        XCTAssertEqual(library["edk2"], .int(0))
        XCTAssertEqual(row["library_kind"], JSONValue.null)
        XCTAssertEqual(row["library_entry"], JSONValue.null)
        XCTAssertEqual(row["review_level"]?.stringValue, "partial")
    }

    /// The registry's code is what `part: instructions` answers: each at its
    /// place in the function, a call by the name its callee has now.
    func testTheRegistryShowsItsCodeWithTheCalleesName() async throws {
        let store = try ContentStore(root: directory)
        let caller = LibraryBody(size: 0x20, full: "1111111111111111", specific: "aaaaaaaaaaaaaaaa")
        let callee = LibraryBody(size: 0x10, full: "2222222222222222", specific: "bbbbbbbbbbbbbbbb")
        func entry(_ name: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["name": name, "kind": "edk2"], options: .sortedKeys)
        }
        let artifact = """
            {"script_version": 10, "ghidra": "12.1.2", "functions": [
              {"entry": "0x1000", "name": "CopyMemFastcall", "c": "text", "body": "\(caller.key)", "callees": ["0x1040"],
               "instructions": [{"address": "0x1000", "bytes": "E8 3B 00 00 00", "mnemonic": "CALL", "text": "CALL 0x00001040",
                                 "flow": "CALL", "references": [{"to": "0x1040", "type": "UNCONDITIONAL_CALL"}]}]},
              {"entry": "0x1040", "name": "InternalMemCopyMem", "c": "text", "body": "\(callee.key)", "callers": ["0x1000"],
               "instructions": [{"address": "0x1040", "bytes": "C3", "mnemonic": "RET", "text": "RET"}]}
            ]}
            """
        try store.putCodedEntries(module: module.sha256, rev: 1, by: "agent", proposals: [
            LibraryProposal(body: caller, name: "CopyMemFastcall", kind: "edk2", address: "0x1000", entry: try entry("CopyMemFastcall")),
            LibraryProposal(body: callee, name: "InternalMemCopyMem", kind: "edk2", address: "0x1040", entry: try entry("InternalMemCopyMem"))
        ], artifact: Data(artifact.utf8))
        try store.putAnalysis(module: module, recipe: recipe, artifact: Data(artifact.utf8))
        let tool = try XCTUnwrap(readings().tools().first { $0.name == "library_registry" })
        do {
        guard case .json(.object(let answer)) = try await tool.run(AgentCall(tool: "library_registry", arguments: AgentArguments([
            "id": .string(caller.key), "part": .string("instructions")]))) else { return XCTFail("not an object") }
        let row = try XCTUnwrap(answer["items"]?.arrayValue?.first)
        XCTAssertEqual(row["offset"]?.stringValue, "0x0")
        XCTAssertEqual(row["text"]?.stringValue, "CALL InternalMemCopyMem")
        XCTAssertNil(row["address"])
        } catch { XCTFail(String(reflecting: error)) }
    }

    /// `live` and `unpublished_writes`: the stored analysis is not the live
    /// program, and the answer says when an owner holds writes it has not
    /// got — the trap of reading a publish-old C after an apply.
    func testTheQuerySaysWhenTheStoredAnalysisIsBehindTheLiveProgram() async throws {
        try ContentStore(root: directory).putAnalysis(module: module, recipe: recipe,
                                                      artifact: Data(Self.artifact.utf8))
        let open = readings()
        open.liveState = { _ in true }
        let behind = try await query(open).run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": .string("c"),
            "function": .string("entry")])))
        guard case .json(.object(let body)) = behind else { return XCTFail("not an object: \(behind)") }
        XCTAssertEqual(body["live"], .bool(true))
        XCTAssertEqual(body["unpublished_writes"], .bool(true))
        XCTAssertNotNil(body["unpublished_note"])

        let current = readings()
        current.liveState = { _ in false }
        let saved = try await query(current).run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex)])))
        guard case .json(.object(let savedBody)) = saved else { return XCTFail("not an object: \(saved)") }
        XCTAssertEqual(savedBody["live"], .bool(true))
        XCTAssertEqual(savedBody["unpublished_writes"], .bool(false))
        XCTAssertNil(savedBody["unpublished_note"])
        XCTAssertNotNil(savedBody["library"], "the registry block is still there")

        let closed = readings()
        closed.liveState = { _ in nil }
        let noOwner = try await query(closed).run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex)])))
        guard case .json(.object(let closedBody)) = noOwner else { return XCTFail("not an object: \(noOwner)") }
        XCTAssertEqual(closedBody["live"], .bool(false))
        XCTAssertNil(closedBody["unpublished_writes"], "nothing is open, nothing is behind")

        // A server that cannot be asked: unknown, so neither field, never `live: false`.
        let unreachable = readings()
        unreachable.liveState = { _ in throw URLError(.cannotConnectToHost) }
        let unknown = try await query(unreachable).run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex)])))
        guard case .json(.object(let unknownBody)) = unknown else { return XCTFail("not an object: \(unknown)") }
        XCTAssertNil(unknownBody["live"])
        XCTAssertNil(unknownBody["unpublished_writes"])
    }

    /// M14, 8: the published description from the store, in parts that are the
    /// text again when put together, whatever its headings and lengths.
    func testAPublishedDescriptionIsReadFromTheStore() async throws {
        let long = String(repeating: "Ж", count: 9_000)
        let text = "# CpuPei\n\nShort.\n\n## What it does\n\n```\n## not a heading\n```\n" + long + "\n\n## Any heading\n\n"
            + String(repeating: "A line — with «quotes».\n", count: 1_500)
        let store = try ContentStore(root: directory)
        let object = try store.putObject(Data(text.utf8))
        try store.putAnalysis(module: module, recipe: recipe, artifact: Data(Self.artifact.utf8),
                              reading: AnalysisReading(rev: 7, description: object))
        let tool = try query(readings())
        func ask(_ more: [String: JSONValue]) async throws -> [String: JSONValue] {
            var arguments = more
            arguments["module"] = .string(module.sha256.hex)
            arguments["what"] = "description"
            let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments(arguments)))
            guard case .json(.object(let members)) = answer else { throw AgentToolError("not an object") }
            XCTAssertLessThanOrEqual(JSONValue.object(members).encoded().count, AgentServer.Limits().maxAnswerBytes)
            return members
        }
        func all(_ more: [String: JSONValue]) async throws -> (text: String, pages: Int) {
            var joined = "", pages = 0, after: JSONValue?
            repeat {
                var arguments = more
                if let after { arguments["after"] = after }
                let page = try await ask(arguments)
                joined += (page["parts"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined()
                after = page["next"] == .null ? nil : page["next"]
                pages += 1
            } while after != nil && pages < 50
            return (joined, pages)
        }
        let whole = try await all([:])
        XCTAssertEqual(Data(whole.text.utf8), Data(text.utf8))
        XCTAssertGreaterThan(whole.pages, 1)

        let outline = try await ask(["outline": true])
        XCTAssertNil(outline["parts"])
        XCTAssertEqual(outline["revision"], .int(7))
        XCTAssertEqual(outline["bytes"], .int(Int64(text.utf8.count)))
        XCTAssertEqual(outline["sections"]?.arrayValue?.compactMap { $0["section"]?.stringValue },
                       ["summary", "What it does", "Any heading"])
        let summary = try await all(["section": "summary"])
        XCTAssertEqual(summary.text, "# CpuPei\n\nShort.\n\n")
        let section = try await all(["section": "## Any heading"])
        XCTAssertTrue(section.text.hasPrefix("## Any heading\n") && text.hasSuffix(section.text))

        for refused: [String: JSONValue] in [["section": "Terms"], ["section": "summary", "outline": true], ["name": "x"]] {
            do { _ = try await ask(refused); XCTFail("\(refused) is refused") } catch is AgentToolError {}
        }
        do {
            _ = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
                "module": .string(module.sha256.hex), "outline": true])))
            XCTFail("`outline` is for the description")
        } catch is AgentToolError {}
    }

    /// None is an answer; one that cannot be read is not "none".
    func testADescriptionThatIsNotThereIsToldFromOneThatCannotBeRead() async throws {
        let store = try ContentStore(root: directory)
        let question = AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": "description"]))
        try store.putAnalysis(module: module, recipe: recipe, artifact: Data(Self.artifact.utf8),
                              reading: AnalysisReading(rev: 1))
        let section = AgentCall(tool: "code_query", arguments: AgentArguments([
            "module": .string(module.sha256.hex), "what": "description", "section": "Failures"]))
        for asked in [question, section] {
            guard case .json(.object(let none)) = try await query(readings()).run(asked) else { return XCTFail("not an object") }
            XCTAssertEqual(none["bytes"], .int(0))
            XCTAssertEqual(none["sections"], .array([]))
            XCTAssertEqual(none["parts"], .array([]))
            XCTAssertEqual(none["next"], .null)
        }

        let object = try store.putObject(Data("# A\n".utf8))
        try store.putAnalysis(module: module, recipe: recipe, artifact: Data(Self.artifact.utf8),
                              reading: AnalysisReading(rev: 2, description: object))
        let held = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.path.replacingOccurrences(of: "/", with: "").contains(object.hex)
                || $0.lastPathComponent.hasPrefix(object.hex.dropFirst(2)) })
        try FileManager.default.removeItem(at: held)
        do {
            _ = try await query(readings()).run(question)
            XCTFail("a text that cannot be read is not an empty one")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("could not be read"), error.message)
        }
    }

    func testAModuleTheStoreHasNothingForIsRefusedByName() async throws {
        _ = try ContentStore(root: directory)
        let other = SHA256Digest(data: Data("other".utf8)).hex
        do {
            _ = try await query(readings()).run(AgentCall(tool: "code_query", arguments: AgentArguments([
                "module": .string(other)])))
            XCTFail("read an analysis the store has not got")
        } catch let error as AgentToolError {
            XCTAssertEqual(error.message, "The store has no readable analysis of module \(other).")
        }
    }

    /// The library registry: its entries narrowed by kind and name, and one
    /// entry with its review and its history.
    func testTheLibraryRegistryListsEntriesAndOpensOne() async throws {
        let store = try ContentStore(root: directory)
        func proposal(_ name: String, _ kind: String, _ specific: String) throws -> LibraryProposal {
            let entry = try JSONSerialization.data(withJSONObject: ["name": name, "plate": "evidence"],
                                                   options: .sortedKeys)
            return LibraryProposal(body: LibraryBody(size: 0x20, full: "00112233445566aa", specific: specific),
                                   name: name, kind: kind, address: "0x1000", entry: entry)
        }
        try store.putCodedEntries(module: module.sha256, rev: 3, by: "agent", proposals: [
            try proposal("SetMem", "edk2", "0000000000000001"),
            try proposal("LibAmdIoWrite", "amd", "0000000000000002")
        ])
        let tool = try XCTUnwrap(readings().tools().first { $0.name == "library_registry" })

        let amd = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(["kind": "amd"])))
        guard case .json(.object(let list)) = amd else { return XCTFail("not an object: \(amd)") }
        XCTAssertEqual(list["total"], .int(1))
        let first = try XCTUnwrap(list["entries"]?.arrayValue?.first)
        XCTAssertEqual(first["name"]?.stringValue, "LibAmdIoWrite")
        XCTAssertEqual(first["source"]?["module"]?.stringValue, module.sha256.hex)

        let id = try XCTUnwrap(first["id"]?.stringValue)
        let one = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(["id": .string(id)])))
        guard case .json(.object(let entry)) = one else { return XCTFail("not an object: \(one)") }
        XCTAssertEqual(entry["review"]?["plate"]?.stringValue, "evidence")
        XCTAssertEqual(entry["history"]?.arrayValue?.count, 1)

        do {
            _ = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(["id": "nothing"])))
            XCTFail("opened an entry the registry has not got")
        } catch is AgentToolError {}
    }

    /// An entry with a recorded function stays readable: the answer has its C
    /// and sizes for the bulk, which is read apart a page at a time, and the
    /// lists are narrowed and paged beside it.
    func testALargeRecordedFunctionIsReadInParts() async throws {
        let store = try ContentStore(root: directory)
        let instructions = (0..<500).map { ["address": "0x\(String($0, radix: 16))", "text": String(repeating: "x", count: 200)] }
        let entry = try JSONSerialization.data(withJSONObject: [
            "name": "LargeOne", "plate": "evidence", "signature": "VOID LargeOne(VOID)",
            "locals": [["name": "Index", "storage": "EAX:4"]], "constants": [["name": "SIZE", "value": 4]],
            "comments": [["offset": "0x4", "kind": "pre", "text": "step"]],
            "function": ["name": "LargeOne", "c": "void LargeOne(void) {}", "instructions": instructions,
                         "c_spans": [[1, 2, "comment"]]]
        ], options: .sortedKeys)
        try store.putCodedEntries(module: module.sha256, rev: 3, by: "agent", proposals: [
            LibraryProposal(body: LibraryBody(size: 0x20, full: "00112233445566aa", specific: "0000000000000001"),
                            name: "LargeOne", kind: "edk2", address: "0x1000", entry: entry)
        ])
        let tool = try XCTUnwrap(readings().tools().first { $0.name == "library_registry" })
        func run(_ values: [String: JSONValue]) async throws -> JSONValue {
            let answer = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(values, answerBound: 24 << 10)))
            guard case .json(let json) = answer else { throw AgentToolError("not json") }
            return json
        }
        let id = "20-00112233445566aa-0000000000000001"
        let whole = try await run(["id": .string(id)])
        XCTAssertLessThan(whole.encoded().count, 24 << 10)
        // The header: signature and plate; C, locals, constants and comments are parts.
        XCTAssertEqual(whole["review"]?["plate"]?.stringValue, "evidence")
        XCTAssertEqual(whole["review"]?["signature"]?.stringValue, "VOID LargeOne(VOID)")
        XCTAssertNil(whole["review"]?["function"]?["c"])
        XCTAssertNil(whole["review"]?["locals"])
        XCTAssertNil(whole["review"]?["constants"])
        XCTAssertNil(whole["review"]?["comments"])
        XCTAssertNil(whole["review"]?["function"]?["instructions"])
        XCTAssertEqual(whole["function_parts"]?["instructions"]?["items"], .int(500))
        XCTAssertEqual(whole["function_parts"]?["c"]?["items"], .int(1))
        XCTAssertEqual(whole["function_parts"]?["locals"]?["items"], .int(1))
        let c = try await run(["id": .string(id), "part": "c"])
        XCTAssertEqual(c["value"]?.stringValue, "void LargeOne(void) {}")
        let locals = try await run(["id": .string(id), "part": "locals"])
        XCTAssertEqual(locals["items"]?.arrayValue?.count, 1)
        let comments = try await run(["id": .string(id), "part": "comments"])
        XCTAssertEqual(comments["items"]?.arrayValue?.first?["text"]?.stringValue, "step")
        let verbose = try await run(["id": .string(id), "verbose": true])
        XCTAssertEqual(verbose["review"]?["function"]?["c"]?.stringValue, "void LargeOne(void) {}")
        XCTAssertEqual(verbose["review"]?["constants"]?.arrayValue?.count, 1)
        XCTAssertNil(verbose["review"]?["function"]?["instructions"])

        var read = 0
        var after: String?
        repeat {
            var values: [String: JSONValue] = ["id": .string(id), "part": "instructions", "limit": .int(1000)]
            if let after { values["after"] = .string(after) }
            let page = try await run(values)
            XCTAssertLessThanOrEqual(page.encoded().count, 24 << 10)
            read += page["items"]?.arrayValue?.count ?? 0
            after = page["next"]?.stringValue
        } while after != nil
        XCTAssertEqual(read, 500)
        do {
            _ = try await run(["part": "instructions"])
            XCTFail("read a part of no entry")
        } catch is AgentToolError {}
    }

    /// A body taken out reads with its version and history, and a filtered
    /// list carries only what it matches, the rest as totals.
    func testTheRegistryListsNarrowAndATakenOutEntryKeepsItsHistory() async throws {
        let store = try ContentStore(root: directory)
        func proposal(_ name: String, _ specific: String) throws -> LibraryProposal {
            LibraryProposal(body: LibraryBody(size: 0x20, full: "00112233445566aa", specific: specific), name: name,
                            kind: "edk2", address: "0x1000",
                            entry: try JSONSerialization.data(withJSONObject: ["name": name, "plate": "evidence"], options: .sortedKeys))
        }
        try store.putCodedEntries(module: module.sha256, rev: 3, by: "agent", proposals: [
            try proposal("GoneOne", "0000000000000001"), try proposal("KeptOne", "0000000000000002")
        ])
        let gone = "20-00112233445566aa-0000000000000001"
        let kept = "20-00112233445566aa-0000000000000002"
        _ = try store.changeLibrary(LibraryChange(action: .takeOut, id: gone, reason: "reads module data"), by: "agent")
        _ = try store.changeLibrary(LibraryChange(action: .cite, id: kept, file: "a.c", line: 7), by: "agent")
        let tool = try XCTUnwrap(readings().tools().first { $0.name == "library_registry" })
        func run(_ values: [String: JSONValue]) async throws -> JSONValue {
            guard case .json(let json) = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(values))) else {
                throw AgentToolError("not json")
            }
            return json
        }
        let plain = try await run([:])
        XCTAssertEqual(plain["entries"]?.arrayValue?.count, 1)
        XCTAssertNil(plain["taken_out"])
        XCTAssertEqual(plain["taken_out_total"], .int(1))
        XCTAssertEqual(plain["sources_total"], .int(1))

        let out = try await run(["show": "taken_out"])
        XCTAssertEqual(out["taken_out"]?.arrayValue?.first?["reason"]?.stringValue, "reads module data")
        let cited = try await run(["show": "sources", "search": "kept"])
        XCTAssertEqual(cited["sources"]?.arrayValue?.first?["citations"]?.arrayValue?.first?["line"], .int(7))
        let narrow = try await run(["search": "kept"])
        XCTAssertEqual(narrow["taken_out_total"], .int(0))
        let noCitation = try await run(["show": "sources", "search": "gone"])
        XCTAssertEqual(noCitation["sources"]?.arrayValue?.count, 0)

        let entry = try await run(["id": .string(gone)])
        XCTAssertEqual(entry["name"]?.stringValue, "GoneOne")
        XCTAssertNotNil(entry["version"])
        XCTAssertGreaterThan(entry["history"]?.arrayValue?.count ?? 0, 0)
    }

    /// An EC firmware image's node is read by its module's identity — the
    /// image's extent with the byte the EC rewrites normalised — not by the
    /// SHA-256 of the node's bytes; a node that is no module is refused in
    /// words that name both kinds.
    func testANodeHoldingAnECImageReadsItsModule() async throws {
        var bytes = [UInt8](repeating: 0xFF, count: 0x4000)
        bytes.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x00])
        bytes.replaceSubrange(0x80..<0x90, with: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0x94, 0x85, 0x12,
                                                  0x5A, 0x5A, 0xAA, 0xAF, 0x55, 0x55])
        bytes.replaceSubrange(0x90..<0xA0, with: Array("ITE8380-EC-V9.99".utf8))
        for at in 0xA0..<0x200 { bytes[at] = 0x11 }
        let digest = GhidraHost.moduleDigest(of: Data(bytes))
        XCTAssertNotEqual(digest, SHA256Digest(data: Data(bytes)))
        try ContentStore(root: directory).putAnalysis(
            module: ModuleIdentity(sha256: digest, size: 0x200, name: "ITE8380-EC-V9.99", kind: "EC",
                                   language: "NDS32:LE:32:default"),
            recipe: recipe, artifact: Data(Self.artifact.utf8))
        let tree = UEFIParser.parse(bytes)
        let node = try XCTUnwrap(tree.allNodes.first { $0.children.first?.kind == .ecImagePart })
        let tool = try query(readings([Document("d1", "ec.bin", bytes: bytes)]))
        let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "document": "d1", "node": .string(node.id.description), "what": "functions"])))
        guard case .json(.object(let members)) = answer else { return XCTFail("not an object: \(answer)") }
        XCTAssertEqual(members["sha256"]?.stringValue, digest.hex)
        XCTAssertEqual(members["module"]?.stringValue, "ITE8380-EC-V9.99")

        let part = try XCTUnwrap(node.children.first)
        do {
            _ = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
                "document": "d1", "node": .string(part.id.description)])))
            XCTFail("answered about a part of the image")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("nor an EC firmware image"), error.message)
        }
    }

    /// An EC module's reading names each record of its profile with its
    /// status — `unanswered` for one the review has not set — beside the
    /// interfaces (the same item `code_modules` lists).
    func testAnECModuleListsItsRecordStatuses() async throws {
        var bytes = [UInt8](repeating: 0xFF, count: 0x4000)
        bytes.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x00])
        bytes.replaceSubrange(0x80..<0x90, with: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0x94, 0x85, 0x12,
                                                  0x5A, 0x5A, 0xAA, 0xAF, 0x55, 0x55])
        bytes.replaceSubrange(0x90..<0xA0, with: Array("ITE8380-EC-V9.99".utf8))
        for at in 0xA0..<0x200 { bytes[at] = 0x11 }
        let digest = GhidraHost.moduleDigest(of: Data(bytes))
        try ContentStore(root: directory).putAnalysis(
            module: ModuleIdentity(sha256: digest, size: 0x200, name: "ITE8380-EC-V9.99", kind: "EC",
                                   language: "NDS32:LE:32:default"),
            recipe: recipe, artifact: Data(Self.artifact.utf8),
            reading: AnalysisReading(rev: 2, profile: "ec-ite-nds32@2",
                                     records: ["irq_map": "complete", "ec_ram": "partial", "gpio": "none"]))
        let tree = UEFIParser.parse(bytes)
        let node = try XCTUnwrap(tree.allNodes.first { $0.children.first?.kind == .ecImagePart })
        let tool = try query(readings([Document("d1", "ec.bin", bytes: bytes)]))
        let answer = try await tool.run(AgentCall(tool: "code_query", arguments: AgentArguments([
            "document": "d1", "node": .string(node.id.description), "what": "functions"])))
        guard case .json(.object(let members)) = answer else { return XCTFail("not an object: \(answer)") }
        XCTAssertEqual(members["records"], .object([
            "irq_map": "complete", "host_commands": "unanswered", "ec_ram": "partial",
            "smbus_peers": "unanswered", "gpio": "none", "eflash_area": "unanswered"]))
        XCTAssertEqual(members["interfaces"], .null)
    }

    /// A document that is not a module's code and has no `node` given is
    /// refused in the host's words — the app's name its Code panel, the
    /// server's name nothing.
    func testADocumentWithoutANodeIsRefusedInTheHostsWords() async throws {
        let tool = try query(readings([Document("d1", "a.bin")]))
        do {
            _ = try await tool.run(AgentCall(tool: "code_query",
                                             arguments: AgentArguments(["document": "d1"])))
            XCTFail("answered about a document with no node")
        } catch let error as AgentToolError {
            XCTAssertEqual(error.message, "a.bin (d1) is not a Code panel.")
        }
    }
}

private struct Document: AgentDocument {
    let id: String
    let label: String
    var disk: String?
    var bytes: [UInt8]?

    init(_ id: String, _ label: String, disk: String? = nil, bytes: [UInt8]? = nil) {
        self.id = id
        self.label = label
        self.disk = disk
        self.bytes = bytes
    }

    @MainActor func readHost() -> any ToolReadHost {
        // One host per document: the tree it parses is kept, as a pane's is.
        if let bytes { return Host.shared(label, bytes) }
        return Host(fileName: label)
    }
}

private struct BytesReader: ToolContentReader {
    let bytes: [UInt8]
    var size: UInt64 { UInt64(bytes.count) }
    func read(at offset: UInt64, length: Int) throws -> [UInt8] {
        guard Int(offset) + length <= bytes.count else { throw AgentToolError("past the end") }
        return Array(bytes[Int(offset)..<(Int(offset) + length)])
    }
}

@MainActor
private final class Documents: AgentDocumentSet {
    let list: [Document]
    init(_ list: [Document]) { self.list = list }
    func documents() -> [any AgentDocument] { list }
    func resolve(_ document: String?) throws -> any AgentDocument {
        try AgentDocumentRule.resolve(document, in: list, noneOpen: "Nothing is open here.")
    }
}

@MainActor
private final class Host: ToolReadHost {
    let fileName: String
    let bytes: [UInt8]?
    private static var hosts: [String: Host] = [:]
    static func shared(_ label: String, _ bytes: [UInt8]) -> Host {
        if let host = hosts[label], host.bytes == bytes { return host }
        let host = Host(fileName: label, bytes: bytes)
        hosts[label] = host
        return host
    }
    init(fileName: String, bytes: [UInt8]? = nil) {
        self.fileName = fileName
        self.bytes = bytes
    }
    var contentSize: UInt64 { UInt64(bytes?.count ?? 0) }
    func read(_ range: Range<UInt64>) throws -> [UInt8] {
        guard let bytes else { return [] }
        return Array(bytes[Int(range.lowerBound)..<Int(range.upperBound)])
    }
    func snapshot() throws -> any ToolContentReader {
        guard let bytes else { throw AgentToolError("no bytes") }
        return BytesReader(bytes: bytes)
    }
    private lazy var tree: LazyUEFITree? = bytes.map { LazyUEFITree($0) }
}

extension Host: UEFITreeProviding {
    func uefiTree() -> LazyUEFITree? { tree }
    func openUEFIRows() -> Set<NodeID> { [] }
    func setOpenUEFIRows(_ rows: Set<NodeID>) {}
}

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

/// Issue 5b7aac4f: `code_modules` on a large dump overran the answer's bound
/// in one; it comes in pages that each fit, and `next` walks them all.
final class CodeModulesPageTests: XCTestCase {
    private let bound = 98_304

    private func row(_ id: String) -> JSONValue {
        .object(["node": .string(id), "interfaces": .string(String(repeating: "x", count: 2_500))])
    }

    func testPagesFitTheBoundAndWalkTheListOnce() throws {
        let ids = (0..<160).map { "0.6.4.0.0.\($0).2" }
        var seen: [String] = []
        var after: JSONValue = .null
        var pages = 0
        repeat {
            var raw: [String: JSONValue] = ["document": "d3"]
            if case .string = after { raw["after"] = after }
            let arguments = AgentArguments(raw, answerBound: bound)
            let answer = try CodeReadings.modulesPage(["document": "d3"], ids: ids, arguments: arguments, row: row)
            XCTAssertLessThanOrEqual(answer.encoded().count, bound)
            guard case .object(let body) = answer, case .array(let rows) = body["modules"] else { return XCTFail() }
            XCTAssertEqual(body["total"], .int(160))
            for case .object(let r) in rows { if case .string(let n) = r["node"] { seen.append(n) } }
            after = body["next"] ?? .null
            pages += 1
        } while after != .null && pages < 20
        XCTAssertEqual(seen, ids)
        XCTAssertGreaterThan(pages, 1)
    }
}

/// Which tools an agent is given through the app
/// (`Design/SERVER_ACCOUNTS.md` §8).
@MainActor
final class AgentAccessTests: XCTestCase {
    private let reading: Set<String> = ["code_query", "code_modules", "code_catalog", "library_registry", "guid_registry",
                                        "register_registry", "ghidra_report_issue", "ghidra_issues", "ghidra_issue_confirm"]

    /// Every tool of the code as the app lists it, and one of its own.
    private var all: [AgentTool] {
        CodeReadings(documents: Documents([]), wording: .app, store: { URL(fileURLWithPath: "/nowhere") },
                     catalogue: { .empty }).tools()
            + GhidraNodeOpen.tools(backend: NoGhidra(), documents: Documents([]), description: "Opens a module.", document: "The dump.")
            + [AgentTool(name: "documents", description: "What is open.") { _ in .json(.object([:])) }]
    }

    private func names(_ access: AgentAccess) -> Set<String> { Set(access.tools(of: all).map(\.name)) }

    func testEachLevelListsItsTools() {
        let registries: Set<String> = ["library_registry", "guid_registry", "register_registry"]
        XCTAssertEqual(names(.told(.review)), Set(all.map(\.name)))
        XCTAssertEqual(names(.earlier), Set(all.map(\.name)))
        XCTAssertEqual(names(.told(.reading)), reading.union(["documents"]))
        XCTAssertEqual(names(.told(.none)), registries.union(["documents", "code_modules", "code_catalog"]))
        XCTAssertEqual(names(.unknown), registries.union(["documents", "code_modules"]))
        XCTAssertEqual(names(.local), registries.union(["documents", "code_modules", "code_query"]))
        XCTAssertEqual(AgentAccess(word: "review"), .told(.review))
        XCTAssertEqual(AgentAccess(word: "a later word"), .told(.none))
        XCTAssertEqual(AgentAccess(word: nil), .earlier)
        XCTAssertEqual([AgentAccess.earlier, .told(.review), .told(.reading), .told(.none), .unknown, .local].map(\.offersKit),
                       [true, true, false, false, false, false])
    }

    /// A tool nobody has put on a list yet is left out below `review`.
    func testANewToolOfTheCodeIsLeftOutUntilItIsNamed() {
        let new = ["ghidra_new", "code_new", "description_new", "new_registry", "open_code"].map { name in
            AgentTool(name: name, description: "New.") { _ in .json(.object([:])) }
        }
        for access in [AgentAccess.told(.reading), .told(.none), .unknown, .local] {
            XCTAssertEqual(access.tools(of: new).map(\.name), ["open_code"], "\(access)")
        }
        XCTAssertEqual(AgentAccess.told(.review).tools(of: new).count, 5)
    }

    /// No text of a listed tool names one that is not.
    func testNoListedToolNamesOneLeftOut() {
        for access in [AgentAccess.told(.reading), .told(.none), .unknown, .local] {
            let given = names(access), gone = Set(all.map(\.name)).subtracting(given)
            XCTAssertFalse(gone.isEmpty)
            for tool in access.tools(of: all) {
                var words = Set<String>()
                var word = ""
                for character in tool.description + " " + tool.inputSchema.jsonText + " " {
                    if character.isLetter || character == "_" { word.append(character) } else { words.insert(word); word = "" }
                }
                XCTAssertEqual(words.filter { gone.contains($0) || $0 == "ghidra_" }, [], "\(access): \(tool.name)")
            }
        }
    }

    /// Without the right to read code the registry gives an entry's header:
    /// neither listed nor taken is what gives the rest.
    func testTheRegistryWithoutCodeHasTheSmallerSchema() async throws {
        let whole = try XCTUnwrap(AgentAccess.told(.reading).tools(of: all).first { $0.name == "library_registry" })
        XCTAssertNotNil(whole.inputSchema["properties"]?["part"])
        for access in [AgentAccess.told(.none), .unknown] {
            let tool = try XCTUnwrap(access.tools(of: all).first { $0.name == "library_registry" })
            for left in ["part", "verbose", "body"] {
                XCTAssertNil(tool.inputSchema["properties"]?[left])
                XCTAssertFalse(tool.description.contains("`\(left)"), tool.description)
                do {
                    _ = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(["id": "x", left: "c"])))
                    XCTFail("\(left) was taken")
                } catch let error as AgentToolError {
                    XCTAssertTrue(error.message.contains("takes no argument `\(left)`"), error.message)
                }
            }
        }
    }

    func testAToolLeftOutIsRefusedWithTheLevelsWords() {
        let known = Set(all.map(\.name))
        XCTAssertTrue(AgentAccess.told(.reading).refusal(of: "ghidra_publish", among: known)?.contains("`analyse`") == true)
        XCTAssertTrue(AgentAccess.told(.none).refusal(of: "code_query", among: known)?.contains("`read`") == true)
        XCTAssertNotNil(AgentAccess.unknown.refusal(of: "code_catalog", among: known))
        XCTAssertNotNil(AgentAccess.local.refusal(of: "code_catalog", among: known))
        XCTAssertNil(AgentAccess.told(.reading).refusal(of: "code_query", among: known))
        XCTAssertNil(AgentAccess.told(.none).refusal(of: "nonsense", among: known))
        XCTAssertNil(AgentAccess.told(.none).refusal(of: "documents", among: known))
        XCTAssertNil(AgentAccess.earlier.refusal(of: "ghidra_publish", among: known))
    }
}
