import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The review's groups (`ghidra_group`): the functions, global variables and
/// types of one subsystem, made, changed and deleted in the program, a thing
/// in one group at most, joined as it is named (`group` on a rename, a datum,
/// a type), and carried by a publish into the artifact, where the code index
/// lists them. Run with `GHIDRA_TYPE_MODULE` naming a UEFI module, or
/// `GHIDRA_EC_MODULE` an EC image; skipped otherwise.
final class GhidraOwnerGroupTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func open() async throws -> ContentStore {
        let environment = ProcessInfo.processInfo.environment
        let uefi = environment["GHIDRA_TYPE_MODULE"].flatMap { $0.isEmpty ? nil : $0 }
        let ec = environment["GHIDRA_EC_MODULE"].flatMap { $0.isEmpty ? nil : $0 }
        guard let path = uefi ?? ec else { throw XCTSkip("neither GHIDRA_TYPE_MODULE nor GHIDRA_EC_MODULE is set") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerGroupTests-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300),
                          writer: store)
        if uefi != nil {
            module = SHA256Digest(data: image)
            _ = try await host.createCached(module: image, name: "Module")
        } else {
            module = GhidraHost.moduleDigest(of: image)
            _ = try await host.createCached(module: image, name: "EcModule", source: .init(document: "dump", node: "0.0.3"))
        }
        try await host.take(module)
        return store
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        try object(try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: body)))
    }

    /// A group write's answer: the group written, and the others it changed by name.
    private func set(_ body: [String: Any]) async throws -> [String: Any] {
        let answer = try await post("/v1/set/group", body)
        XCTAssertNil(answer["groups"], "a write answers its own group, not every group")
        return answer
    }

    private func readGroups() async throws -> [[String: Any]] {
        let answer = try object(try await host.read(module, "/v1/groups", holder: "a reader"))
        return try XCTUnwrap(answer["groups"] as? [[String: Any]])
    }

    private func refused(_ body: [String: Any], at path: String = "/v1/set/group", saying words: String) async {
        do {
            _ = try await post(path, body)
            XCTFail("not refused: \(body)")
        } catch let error as GhidraHostError {
            XCTAssertTrue(error.message.contains(words), error.message)
        } catch {
            XCTFail("\(error)")
        }
    }

    private func published(_ store: ContentStore) async throws -> CodeArtifact {
        _ = try await host.publish(module, by: "agent")
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        return try JSONDecoder().decode(CodeArtifact.self, from: try store.object(manifest.artifact.sha256))
    }

    private func hex(_ address: CodeAddress) -> String { "0x" + String(address.value, radix: 16, uppercase: true) }

    /// Three named globals of the module, in address order: UINT32s the
    /// test names at the start of its first block of RAM, or, in an image
    /// with none (a PE whose data is initialized), its first typed data.
    private func globals(_ artifact: CodeArtifact) async throws -> [String] {
        let entries = Set(artifact.functions.map(\.entry))
        let isRegisters = { (block: CodeArtifact.Block) in
            ["regs", "registers"].contains(block.name.lowercased()) || block.name.lowercased().hasPrefix("mmio")
        }
        let data = artifact.symbols.filter { symbol in
            guard symbol.type != nil, !entries.contains(symbol.address),
                  let block = artifact.blocks.first(where: { $0.start <= symbol.address && symbol.address < $0.end })
            else { return false }
            return block.executable == false && !isRegisters(block)
        }
        guard let ram = artifact.blocks.first(where: { !$0.executable && !$0.initialized && !isRegisters($0) }) else {
            let addresses = data.map { $0.address }.sorted().map(hex)
            guard addresses.count >= 3 else { throw XCTSkip("the module has fewer than three globals") }
            return Array(addresses.prefix(3))
        }
        var made: [String] = []
        for (index, name) in ["gTestGroupFirst", "gTestGroupSecond", "gTestGroupThird"].enumerated() {
            let address = hex(CodeAddress(ram.start.value + UInt64(0x10 + 4 * index)))
            _ = try await post("/v1/set/data", ["address": address, "name": name, "type": "UINT32"])
            made.append(address)
        }
        return made
    }

    func testAGroupIsMadeChangedAndDeletedAndAPublishCarriesIt() async throws {
        let store = try await open()
        let first = try await published(store)
        let all = try await globals(first)
        let (a, b, c) = (all[0], all[1], all[2])
        let function = hex(try XCTUnwrap(first.functions.first { !$0.external && !$0.thunk }?.entry))

        var answer = try await set(["name": "Store", "description": "The variable store's state.",
                                    "variables": [b, a], "functions": [function]])
        var written = try XCTUnwrap(answer["group"] as? [String: Any])
        XCTAssertEqual(written["name"] as? String, "Store")
        XCTAssertEqual(written["variables"] as? [String], [a, b], "in address order")
        XCTAssertEqual(written["functions"] as? [String], [function])
        XCTAssertEqual(written["types"] as? [String], [])
        XCTAssertEqual(written["description"] as? String, "The variable store's state.")
        XCTAssertNil(answer["changed"])

        // A variable joined to another group leaves the first.
        answer = try await set(["name": "Cache", "add": ["variables": [b, c]]])
        written = try XCTUnwrap(answer["group"] as? [String: Any])
        XCTAssertEqual(written["variables"] as? [String], [b, c])
        XCTAssertNil(written["description"])
        XCTAssertEqual(answer["changed"] as? [String], ["Store"])
        var groups = try await readGroups()
        XCTAssertEqual(groups.compactMap { $0["name"] as? String }, ["Store", "Cache"])
        XCTAssertEqual(groups[0]["variables"] as? [String], [a])

        answer = try await set(["name": "Cache", "remove": ["variables": [c]], "description": "Kept reads."])
        written = try XCTUnwrap(answer["group"] as? [String: Any])
        XCTAssertEqual(written["variables"] as? [String], [b])
        XCTAssertEqual(written["description"] as? String, "Kept reads.")

        // A type joins as it is defined, a function as it is named, a datum as it is set.
        let typed = try await post("/v1/type", ["library": "amd", "c": "typedef enum _TEST_GROUP_MODE { TestGroupOff = 0, TestGroupOn = 1 } TEST_GROUP_MODE;",
                                                "group": "Cache"])
        XCTAssertEqual(typed["group"] as? String, "Cache")
        let renamed = try await post("/v1/rename/function", ["address": function, "name": "TestGroupedFunction",
                                                             "group": "Cache"])
        XCTAssertEqual(renamed["group"] as? String, "Cache")
        _ = try await post("/v1/set/data", ["address": c, "name": "gTestGroupedDatum", "group": "Cache"])
        groups = try await readGroups()
        XCTAssertEqual(groups[0]["functions"] as? [String], [], "the function left Store")
        XCTAssertEqual(groups[1]["functions"] as? [String], [function])
        XCTAssertEqual(groups[1]["variables"] as? [String], [b, c])
        XCTAssertEqual(groups[1]["types"] as? [String], ["TEST_GROUP_MODE"])

        let artifact = try await published(store)
        XCTAssertEqual(artifact.groups.map(\.name), ["Store", "Cache"])
        XCTAssertEqual(artifact.groups.first?.description, "The variable store's state.")
        XCTAssertEqual(artifact.groups.last?.variables.map(hex), [b, c])
        XCTAssertEqual(artifact.groups.last?.functions.map(hex), [function])
        XCTAssertEqual(artifact.groups.last?.types, ["TEST_GROUP_MODE"])
        let nodes = CodeNodes(artifact: artifact)
        // The type names no C, so it has no node; the group lists its function.
        XCTAssertEqual(nodes.groups.last?.functions.map(hex), [function])

        // The review document carries them: a revision of groups alone is a revision.
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let review = try object(try store.object(try XCTUnwrap(manifest.reading?.review)))
        XCTAssertEqual((review["groups"] as? [[String: Any]])?.compactMap { $0["name"] as? String },
                       ["Store", "Cache"])

        // A group whose last member leaves is deleted; `delete` deletes one.
        answer = try await set(["name": "Cache", "add": ["variables": [a]]])
        XCTAssertEqual(answer["deleted"] as? [String], ["Store"])
        groups = try await readGroups()
        XCTAssertEqual(groups.compactMap { $0["name"] as? String }, ["Cache"])
        answer = try await set(["name": "Cache", "delete": true])
        XCTAssertNil(answer["group"])
        XCTAssertEqual(answer["deleted"] as? [String], ["Cache"])
        let none = try await readGroups()
        XCTAssertEqual(none.count, 0)
    }

    /// An enum only a global is declared with — its members printed where
    /// the global is written — is exported with the artifact, so it has its
    /// node and its members lead to it.
    func testAnEnumOnlyAGlobalCarriesIsExported() async throws {
        let store = try await open()
        let first = try await published(store)
        let global = try await globals(first)[0]
        _ = try await post("/v1/type", ["library": "amd", "c": "typedef enum _TEST_GLOBAL_CAUSE { TestCauseA = 0xEC, TestCauseB = 0xFD } TEST_GLOBAL_CAUSE;"])
        _ = try await post("/v1/set/data", ["address": global, "name": "gTestGlobalCause", "type": "TEST_GLOBAL_CAUSE"])
        let artifact = try await published(store)
        XCTAssertTrue(artifact.types.contains { $0.name == "TEST_GLOBAL_CAUSE" }, "exported for the global")
        let node = try XCTUnwrap(CodeNodes(artifact: artifact).nodes.first { $0.name == "TEST_GLOBAL_CAUSE" })
        XCTAssertEqual(node.kind, .constant)
        XCTAssertTrue(node.c.contains("TestCauseB"))
    }

    func testWhatIsNotAGroupIsRefused() async throws {
        let store = try await open()
        let a = try await globals(try await published(store))[0]
        await refused(["variables": [a]], saying: "name")
        await refused(["name": "X", "variables": ["0x1"]], saying: "holds no global variable")
        await refused(["name": "X", "functions": ["0x1"]], saying: "no function's entry")
        await refused(["name": "X", "types": ["NO_SUCH_TYPE_HERE"]], saying: "no type the module holds")
        await refused(["name": "X"], saying: "needs its members")
        await refused(["name": "X", "variables": [a], "add": ["variables": [a]]], saying: "`variables` for the whole group")
        await refused(["name": "X", "add": [a]], saying: "an object of lists")
        await refused(["name": "X", "add": ["members": [a]]], saying: "is not a kind")
        await refused(["name": "X", "delete": true], saying: "no group named")
        await refused(["name": String(repeating: "N", count: 65), "variables": [a]], saying: "64")
        await refused(["name": "X", "members": [a]], saying: "is not a field")
        _ = try await set(["name": "X", "variables": [a]])
        await refused(["name": "X", "delete": true, "description": "d"], saying: "only the group's `name`")
        await refused(["name": "X", "add": ["variables": [a]], "remove": ["variables": [a]]],
                      saying: "both in `add` and in `remove`")
        await refused(["name": "X", "remove": ["variables": ["0x1"]]], saying: "is not in the group")
        // A refused group undoes the write it came with.
        await refused(["address": a, "name": "gNotKept", "group": String(repeating: "N", count: 65)],
                      at: "/v1/set/data", saying: "64")
        let data = try object(try await host.read(module, "/v1/data", holder: "a reader"))
        XCTAssertFalse("\(data)".contains("gNotKept"))
    }
}
