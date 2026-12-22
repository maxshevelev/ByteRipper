import Foundation
import XCTest
@testable import CodeAnalysis

/// A revision's code index, made by the store that holds the artifact and
/// kept beside it: a function a new revision did not change keeps its
/// usages, and nothing is made twice.
final class ContentStoreCodeIndexTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContentStoreCodeIndexTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private let module = SHA256Digest(data: Data("module".utf8))
    private var recipes = 0

    /// The artifact as an analysis of the module: the store makes an index
    /// only for a module that names the artifact.
    private func recorded(_ store: ContentStore, _ data: Data) throws -> SHA256Digest {
        recipes += 1
        let identity = ModuleIdentity(sha256: module, size: 6, name: "M", kind: "PE32",
                                      language: "x86:LE:32:default", imageBase: "0x0")
        let recipe = AnalysisRecipe(id: "r\(recipes)", exporter: 13, ghidra: "12.2", script: "ExportCode.java")
        return try store.putAnalysis(module: identity, recipe: recipe, artifact: data).artifact.sha256
    }

    /// Two functions: `Fan` writes `gFan`, `Idle` reads it — or, with
    /// `changed`, writes it too.
    private func artifact(changed: Bool = false) throws -> Data {
        func spans(_ c: String, _ marks: [(String, String, String?)]) -> [[Any]] {
            let text = c as NSString
            return marks.map { word, kind, target in
                let r = text.range(of: word)
                return target.map { [r.location, r.length, kind, $0] } ?? [r.location, r.length, kind]
            }
        }
        let fan = "void Fan(void)\n{\n  gFan = 1;\n}"
        let idle = changed ? "void Idle(void)\n{\n  gFan = 0;\n}" : "void Idle(void)\n{\n  if (gFan != 0) return;\n}"
        let json: [String: Any] = [
            "script_version": 13, "ghidra": "12.2",
            "blocks": [["name": "ram", "start": "0x80000", "end": "0x80FFF", "executable": false, "initialized": false]],
            "symbols": [["address": "0x80000", "name": "gFan", "type": "UINT8", "source": "USER_DEFINED"]],
            "functions": [
                ["entry": "0x100", "name": "Fan", "c": fan,
                 "c_spans": spans(fan, [("Fan", "function", "0x100"), ("gFan", "global", "0x80000")])],
                ["entry": "0x200", "name": "Idle", "c": idle,
                 "c_spans": spans(idle, [("Idle", "function", "0x200"), ("gFan", "global", "0x80000")])]]]
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    func testTheIndexHoldsTheNodesAndEveryFunctionsUsages() throws {
        let store = try ContentStore(root: folder)
        let digest = try recorded(store, try artifact())
        let record = try store.codeIndex(of: digest, module: module)
        XCTAssertEqual(record.functions.map(\.entry), [CodeAddress(0x100), CodeAddress(0x200)])
        XCTAssertNil(record.module, "the store has no bytes of the module")

        let (nodes, usages) = try store.codeIndexContents(record)
        XCTAssertEqual(nodes.nodes.map(\.name), ["Variables"])
        let gFan = usages.usages(of: .global(CodeAddress(0x80000)))
        XCTAssertEqual(gFan.map(\.kind), [.definition, .write, .read])
        XCTAssertEqual(gFan.map(\.place), [.node(0), .function(CodeAddress(0x100)), .function(CodeAddress(0x200))])
        XCTAssertEqual(gFan[1].lineText, "  gFan = 1;")
        XCTAssertEqual(gFan[0].lineText, "UINT8 gFan; /* at 0x80000 */")

        XCTAssertEqual(try store.codeIndex(of: digest, module: module), record, "kept, not made again")
        let other = SHA256Digest(data: Data("other".utf8))
        XCTAssertThrowsError(try store.codeIndex(of: digest, module: other), "another module does not name it")
        XCTAssertEqual(store.storedCodeIndex(of: digest), record, "and the kept record stays")
    }

    /// A mirror whose server keeps an index of another version says so,
    /// rather than call the store broken.
    func testAMirrorSaysTheServersIndexIsOfAnotherVersion() throws {
        let server = try ContentStore(root: folder.appendingPathComponent("server"))
        let digest = try recorded(server, try artifact())
        var record = try server.codeIndex(of: digest, module: module)
        record = CodeIndexRecord(version: CodeIndexRecord.currentVersion - 1, artifact: record.artifact,
                                 module: record.module, registry: record.registry, functions: record.functions,
                                 nodes: record.nodes)
        let served = try JSONEncoder().encode(record)
        var mirror = try ContentStore(root: folder.appendingPathComponent("mirror"))
        mirror.partSource = ContentStore.PartSource(root: { _ in nil }, files: { _ in [:] },
                                                    index: { _, _ in served })
        XCTAssertThrowsError(try mirror.codeIndex(of: digest, module: module)) { error in
            XCTAssertEqual(error as? CodeAnalysisError,
                           .indexVersion(found: CodeIndexRecord.currentVersion - 1, expected: CodeIndexRecord.currentVersion))
        }
    }

    /// An index whose nodes an earlier build wrote is made again by the store
    /// that makes indexes; a mirror shows it as it is, whichever of the two is
    /// the older, so an app and a server need not be updated together.
    func testNodesOfAnEarlierTextAreMadeAgainAndStillReadByAMirror() throws {
        let server = try ContentStore(root: folder.appendingPathComponent("server"))
        let digest = try recorded(server, try artifact())
        let made = try server.codeIndex(of: digest, module: module)
        let earlier = CodeIndexRecord(version: made.version, artifact: made.artifact, module: made.module,
                                      registry: made.registry, functions: made.functions, nodes: made.nodes)
        let kept = server.indexesURL.appendingPathComponent("artifacts/\(digest.hex).json")
        let data = try JSONEncoder().encode(earlier)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("nodesText"), "as an earlier build wrote it")
        try data.write(to: kept)

        var mirror = try ContentStore(root: folder.appendingPathComponent("mirror"))
        mirror.partSource = ContentStore.PartSource(root: { _ in nil }, files: { _ in [:] }, index: { _, _ in data })
        XCTAssertEqual(try mirror.codeIndex(of: digest, module: module), earlier)

        XCTAssertEqual(try server.codeIndex(of: digest, module: module), made, "made again")
        XCTAssertEqual(server.storedCodeIndex(of: digest)?.nodesText, CodeIndexRecord.currentNodesText)
    }

    /// Nodes an index kept before `ungrouped` was written (nodes text 7) are
    /// still read: what no group holds is then not known (nil), never an
    /// empty list — ghidra-ec rule 9 decides from the artifact, not from
    /// here. The store makes such an index again with the list.
    func testNodesKeptWithoutUngroupedAreReadAsNotKnownAndMadeAgain() throws {
        let server = try ContentStore(root: folder.appendingPathComponent("server"))
        let digest = try recorded(server, try artifact())
        let made = try server.codeIndex(of: digest, module: module)
        let current = try server.codeIndexNodes(made)
        XCTAssertNotNil(current.nodes.ungrouped)

        // The nodes object as -187 wrote it: no `ungrouped`.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try server.object(made.nodes)) as? [String: Any])
        var nodes = try XCTUnwrap(object["nodes"] as? [String: Any])
        nodes["ungrouped"] = nil
        object["nodes"] = nodes
        let old = try server.putObject(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
        let earlier = CodeIndexRecord(version: made.version, artifact: made.artifact, module: made.module,
                                      registry: made.registry, functions: made.functions, nodes: old, nodesText: 7)
        XCTAssertNil(try server.codeIndexNodes(earlier).nodes.ungrouped, "not known, not empty")
        try JSONEncoder().encode(earlier).write(to: server.indexesURL.appendingPathComponent("artifacts/\(digest.hex).json"))

        let again = try server.codeIndex(of: digest, module: module)
        XCTAssertEqual(again.nodesText, CodeIndexRecord.currentNodesText)
        XCTAssertEqual(try server.codeIndexNodes(again).nodes.ungrouped, current.nodes.ungrouped, "made again with it")
    }

    /// An index object that is no JSON of its kind is said to be so, with
    /// the reason, and not called a hash mismatch.
    func testAnIndexObjectThatDoesNotDecodeSaysWhy() throws {
        let server = try ContentStore(root: folder.appendingPathComponent("server"))
        let digest = try recorded(server, try artifact())
        let made = try server.codeIndex(of: digest, module: module)
        let junk = try server.putObject(Data(#"{"nodes":{}}"#.utf8))
        let broken = CodeIndexRecord(version: made.version, artifact: made.artifact, module: made.module,
                                     registry: made.registry, functions: made.functions, nodes: junk,
                                     nodesText: made.nodesText)
        XCTAssertThrowsError(try server.codeIndexNodes(broken)) { error in
            let text = String(describing: error)
            XCTAssertFalse(text.contains("does not match its hash"), text)
            XCTAssertTrue(text.contains(junk.hex) && text.contains("cannot be read"), text)
        }
    }

    func testANewRevisionMakesOnlyTheUsagesOfWhatItChanged() throws {
        let store = try ContentStore(root: folder)
        let first = try store.codeIndex(of: try recorded(store, try artifact()), module: module)
        let made = try FileManager.default.contentsOfDirectory(
            at: store.indexesURL.appendingPathComponent("functions"), includingPropertiesForKeys: nil).count
        let second = try store.codeIndex(of: try recorded(store, try artifact(changed: true)), module: module)
        XCTAssertEqual(second.functions[0].usages, first.functions[0].usages, "Fan did not change")
        XCTAssertNotEqual(second.functions[1].usages, first.functions[1].usages)
        let now = try FileManager.default.contentsOfDirectory(
            at: store.indexesURL.appendingPathComponent("functions"), includingPropertiesForKeys: nil).count
        XCTAssertEqual(now, made + 1)
    }

    func testTheModulesBytesArrivingMakeTheIndexAgain() throws {
        let store = try ContentStore(root: folder)
        let bytes = Data("module".utf8)
        let digest = try recorded(store, try artifact())
        XCTAssertNil(try store.codeIndex(of: digest, module: module).module)
        XCTAssertThrowsError(try store.putModuleBytes(Data("other".utf8), module: module))
        try store.putModuleBytes(bytes, module: module)
        XCTAssertEqual(try store.codeIndex(of: digest, module: module).module, module)
    }

    func testAPartComesBackAsItWent() throws {
        let store = try ContentStore(root: folder)
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try artifact())
        let part = CodeUsages.part(of: artifact.functions[1])
        let encoded = try JSONEncoder().encode(part)
        XCTAssertEqual(try JSONDecoder().decode(CodeUsages.Part.self, from: encoded), part)
        var whole = CodeUsages()
        whole.add(function: artifact.functions[1])
        var read = CodeUsages()
        read.add(part, function: artifact.functions[1].entry)
        XCTAssertEqual(read.usages(of: .global(CodeAddress(0x80000))), whole.usages(of: .global(CodeAddress(0x80000))))
        read.removeFunction(artifact.functions[1].entry)
        XCTAssertTrue(read.usages(of: .global(CodeAddress(0x80000))).isEmpty)
        _ = store
    }

    func testACollectionKeepsAKeptArtifactsIndexAndModuleAndDropsTheRest() throws {
        let store = try ContentStore(root: folder)
        let bytes = Data("module".utf8)
        try store.putModuleBytes(bytes, module: module)
        let identity = ModuleIdentity(sha256: module, size: bytes.count, name: "M", kind: "PE32",
                                      language: "x86:LE:32:default", imageBase: "0x0")
        let recipe = AnalysisRecipe(id: "r", exporter: 13, ghidra: "12.2", script: "ExportCode.java")
        let kept = try artifact()
        let keptKey = try XCTUnwrap(try store.putAnalysis(module: identity, recipe: recipe, artifact: kept).key)
        let keptRecord = try store.codeIndex(of: SHA256Digest(data: kept), module: module)
        // An analysis no reference names goes, and its artifact with it.
        let orphan = try store.codeIndex(of: try recorded(store, try artifact(changed: true)), module: module)
        _ = try store.setRef("kept", analyses: [keptKey])
        _ = try store.collectGarbage(dryRun: false, deleteUnreferencedAnalyses: true)
        XCTAssertTrue(store.hasModuleBytes(module))
        XCTAssertTrue(keptRecord.objects.allSatisfy(store.hasObject))
        XCTAssertEqual(store.storedCodeIndex(of: SHA256Digest(data: kept)), keptRecord)
        XCTAssertNil(store.storedCodeIndex(of: orphan.artifact))
        XCTAssertFalse(store.hasObject(orphan.functions[1].usages))
        XCTAssertEqual(orphan.nodes, keptRecord.nodes, "the same nodes are one object, and it stays")
    }
}
