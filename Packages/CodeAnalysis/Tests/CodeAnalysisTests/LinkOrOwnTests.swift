import Foundation
import XCTest
@testable import CodeAnalysis

/// `Design/TOOL_CONTRACTS.md` §7.7: a function of a stored analysis is a link or
/// the module's own, whichever writer the store was given it by, and a write
/// that cannot decide it writes nothing.
final class LinkOrOwnTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private let recipe = AnalysisRecipe(id: "code-v10-types2-ghidra-12.2", exporter: 10, ghidra: "12.2",
                                        script: "ExportCode.java", types: nil, passes: nil)
    private let copy = "15-00112233445566aa-0123456789abcdef"
    private let other = "16-1111111111111111-2222222222222222"
    private let source = SHA256Digest(data: Data("source".utf8))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkOrOwnTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory.appendingPathComponent("store"))
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - What the cases are made of

    private func module(_ name: String) -> ModuleIdentity {
        ModuleIdentity(sha256: SHA256Digest(data: Data(name.utf8)), size: 4, name: name, kind: "pe32",
                       language: "x86:LE:32:default", imageBase: "0x0", phase: nil)
    }

    private func function(_ body: String, name: String = "Copy", bytes: String = "90", at entry: String = "0x10") -> [String: Any] {
        ["entry": entry, "name": name, "name_source": "USER_DEFINED", "c": "text of \(name)", "body": body,
         "instructions": [["address": entry, "bytes": bytes, "text": "NOP"]]]
    }

    private func artifact(_ functions: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["script_version": 10, "ghidra": "12.2", "functions": functions],
                                   options: [.sortedKeys])
    }

    private func code(_ bytes: String = "90") throws -> Data {
        try XCTUnwrap(LibraryCode.build(
            function: ["entry": "0x1000", "instructions": [["address": "0x1000", "bytes": bytes, "text": "NOP"]]],
            number: { _ in nil }, inImage: { _ in false }, label: { _ in nil }))
    }

    /// An entry and its code, as a publish gives both in one change.
    @discardableResult
    private func register(_ body: String, _ name: String, in store: ContentStore? = nil, bytes: String = "90") throws -> LibraryWriteResult {
        let parts = body.split(separator: "-").map(String.init)
        let held = LibraryBody(size: Int(parts[0], radix: 16)!, full: parts[1], specific: parts[2])
        let review = try JSONSerialization.data(withJSONObject: [
            "schema": 1, "name": name, "kind": "edk2", "plate": "the entry's",
            "function": ["entry": "0x1000", "name": name, "c": "entry text of \(name)", "size": 1]], options: .sortedKeys)
        var teaching = LibraryProposal(body: held, name: name, kind: "edk2", address: "0x1000", entry: Data("{}".utf8),
                                       basedOn: body, teachesBytesOnly: true)
        teaching.code = try code(bytes)
        return try (store ?? self.store).changing("a case's entry") { plan in
            _ = try plan.putLibraryEntries(module: source, rev: 1, by: "agent", proposals: [
                LibraryProposal(body: held, name: name, kind: "edk2", address: "0x1000", entry: review)])
            return try plan.putLibraryEntries(module: source, rev: 1, by: "agent", proposals: [teaching])
        }
    }

    private func put(_ name: String, _ functions: [[String: Any]], in store: ContentStore? = nil) throws -> AnalysisManifest {
        try (store ?? self.store).putAnalysis(module: module(name), recipe: recipe, artifact: try artifact(functions), replace: true)
    }

    private func held(_ name: String, in store: ContentStore? = nil) throws -> [String: Any] {
        let store = store ?? self.store!
        let manifest = try XCTUnwrap(try store.analysis(module: module(name).sha256))
        let read = try JSONSerialization.jsonObject(with: try store.object(manifest.artifact.sha256)) as? [String: Any]
        return try XCTUnwrap((read?["functions"] as? [[String: Any]])?.first)
    }

    private func assertLink(_ name: String, to id: String, in store: ContentStore? = nil, line: UInt = #line) throws {
        let function = try held(name, in: store)
        XCTAssertEqual(function["registry"] as? String, id, line: line)
        XCTAssertNil(function["c"], line: line)
        XCTAssertNil(function["instructions"], line: line)
    }

    /// Every file of the store but the objects nothing names, to see that
    /// nothing was written.
    private func files() -> [String: Data] {
        let root = store.root.path
        var found: [String: Data] = [:]
        for case let url as URL in FileManager.default.enumerator(at: store.root, includingPropertiesForKeys: nil)! {
            guard !url.path.hasPrefix(store.objectsURL.path), let data = try? Data(contentsOf: url) else { continue }
            found[String(url.path.dropFirst(root.count))] = data
        }
        return found
    }

    private func damage(_ url: URL) throws { try Data("damaged".utf8).write(to: url) }

    private func assertUnreadable(_ named: String, line: UInt = #line, _ body: () throws -> Void) {
        let before = files()
        XCTAssertThrowsError(try body(), line: line) { error in
            XCTAssertTrue("\(error)".contains(named), "\(error) names \(named)", line: line)
        }
        XCTAssertEqual(files(), before, "nothing is written", line: line)
    }

    // MARK: - S1: whoever writes

    func testAnAnalysisStoresALibraryFunctionAsALink() throws {
        try register(copy, "CopyMem")
        _ = try put("A", [function(copy)])
        try assertLink("A", to: copy)
    }

    func testABundlesTextOfALibraryFunctionBecomesALink() throws {
        let elsewhere = try ContentStore(root: directory.appendingPathComponent("elsewhere"))
        let manifest = try put("A", [function(copy)], in: elsewhere)
        let bundle = directory.appendingPathComponent("a.zip")
        try elsewhere.exportBundle([try XCTUnwrap(manifest.key)], to: bundle)
        try register(copy, "CopyMem")
        XCTAssertEqual(try store.importBundle(from: bundle).imported.count, 1)
        try assertLink("A", to: copy)
    }

    func testABundlesLinkToAnEntryThisRegistryLacksIsNotTaken() throws {
        let elsewhere = try ContentStore(root: directory.appendingPathComponent("elsewhere"))
        try register(copy, "CopyMem", in: elsewhere)
        let manifest = try put("A", [function(copy)], in: elsewhere)
        try assertLink("A", to: copy, in: elsewhere)
        let bundle = directory.appendingPathComponent("a.zip")
        try elsewhere.exportBundle([try XCTUnwrap(manifest.key)], to: bundle)
        let answer = try store.importBundle(from: bundle)
        XCTAssertEqual(answer.imported.count, 0)
        XCTAssertEqual(answer.skipped.count, 1)
        XCTAssertNil(try store.analysis(module: module("A").sha256))
    }

    // MARK: - S2: every module with the entry, or nothing

    func testARestoreLinksTheModulesThatHadTakenTheFunctionBack() throws {
        try register(copy, "CopyMem")
        _ = try put("A", [function(copy)])
        try store.changeLibrary(LibraryChange(action: .takeOut, id: copy, body: copy, reason: "wrong"), by: "admin")
        _ = try put("A", [function(copy)])
        XCTAssertEqual(try held("A")["c"] as? String, "text of Copy", "the module's own while the body is out")
        let answer = try store.changeLibrary(LibraryChange(action: .restore, body: copy, reason: "it was right"), by: "admin")
        try assertLink("A", to: copy)
        XCTAssertEqual(answer.relinked?.map(\.module), [module("A").sha256])
    }

    /// The same bytes pointing at other data are another function, and a split
    /// loses nothing of what says so.
    func testASplitBodyDoesNotTakeTheFunctionThatPointsAtOtherBytes() throws {
        try register(copy, "CopyMem")
        try store.changing("another body of the entry") { plan in
            var index = try plan.libraryIndex()
            index.entries[copy]?.variants.append(LibraryVariant(
                body: LibraryBody(size: 0x16, full: "1111111111111111", specific: "2222222222222222"), module: source,
                referenceBytes: String(repeating: "a", count: 64), code: try plan.putObject(try code()), callees: []))
            index.hold(other, by: copy)
            try plan.putLibraryIndex(index)
        }
        var own = function(other, name: "Own")
        own["reference_bytes"] = String(repeating: "b", count: 64)
        _ = try put("A", [own])
        XCTAssertEqual(try held("A")["c"] as? String, "text of Own")
        try store.changeLibrary(LibraryChange(action: .split, id: copy, body: other, name: "CopyGuid", reason: "another"), by: "admin")
        let split = try XCTUnwrap(try store.libraryIndex().entries[other])
        XCTAssertEqual(split.variants.first?.referenceBytes, String(repeating: "a", count: 64))
        XCTAssertEqual(split.variants.first?.callees, [])
        XCTAssertEqual(split.language, try store.libraryIndex().entries[copy]?.language)
        XCTAssertEqual(try held("A")["c"] as? String, "text of Own", "it is not the entry's")
    }

    /// At a first publish no stored analysis says the module's language yet.
    func testANewEntryIsOfItsModulesLanguageFromItsFirstPublish() throws {
        _ = try store.putAnalysis(module: module("A"), recipe: recipe, artifact: try JSONSerialization.data(withJSONObject: [
            "script_version": 10, "ghidra": "12.2", "program": ["language": "x86:LE:32:default"],
            "functions": [function(copy)]] as [String: Any], options: [.sortedKeys]))
        let review = try JSONSerialization.data(withJSONObject: ["schema": 1, "name": "CopyMem", "kind": "edk2"])
        let body = LibraryBody(size: 0x15, full: "00112233445566aa", specific: "0123456789abcdef")
        var teaching = LibraryProposal(body: body, name: "CopyMem", kind: "edk2", address: "0x1000", entry: Data("{}".utf8),
                                       basedOn: copy, teachesBytesOnly: true)
        teaching.code = try code()
        try store.changing("a first publish") { plan in
            _ = try plan.putLibraryEntries(module: source, rev: 1, by: "agent", proposals: [
                LibraryProposal(body: body, name: "CopyMem", kind: "edk2", address: "0x1000", entry: review)],
                                           language: "x86:LE:64:default")
            _ = try plan.putLibraryEntries(module: source, rev: 1, by: "agent", proposals: [teaching])
        }
        XCTAssertEqual(try store.libraryIndex().entries[copy]?.language, "x86:64")
        XCTAssertEqual(try held("A")["c"] as? String, "text of Copy", "a 32-bit module's is another function")
    }

    /// The module that made the entry cut its function again; another module
    /// links to the body it was, and reads it until its own publish.
    func testALinkToABodyCutAgainReadsItsRecord() throws {
        try register(copy, "CopyMem")
        _ = try put("A", [function(copy)])
        let review = try store.object(try XCTUnwrap(try store.libraryIndex().entries[copy]).entry)
        let cut = LibraryBody(size: 0x16, full: "1111111111111111", specific: "2222222222222222")
        var teaching = LibraryProposal(body: cut, name: "CopyMem", kind: "edk2", address: "0x1000", entry: Data("{}".utf8),
                                       basedOn: copy, teachesBytesOnly: true)
        teaching.code = try code()
        try store.changing("the function cut again") { plan in
            let written = try plan.putLibraryEntries(module: source, rev: 2, by: "agent", proposals: [
                LibraryProposal(body: cut, name: "CopyMem", kind: "edk2", address: "0x1000", entry: review, variantOf: copy)],
                                                     take: .these([copy: "a block was bytes"]))
            XCTAssertEqual(written.updated.map(\.id), [copy], "\(written)")
            _ = try plan.putLibraryEntries(module: source, rev: 2, by: "agent", proposals: [teaching])
        }
        _ = try store.collectGarbage(dryRun: false)
        try assertLink("A", to: copy)
        let function = try read("A")
        XCTAssertEqual(function.c, "entry text of CopyMem")
        XCTAssertEqual(function.instructions.count, 1)
    }

    /// A body split off is followed to its own entry, not to another that
    /// holds the same bytes and calls something else.
    func testASplitIsFollowedToItsOwnEntry() {
        func entry(_ name: String, _ key: String) -> LibraryIndexEntry {
            LibraryIndexEntry(version: 1, entry: source, name: name, kind: "edk2",
                              source: LibrarySource(module: source, address: "0x10", rev: 1, by: "agent"),
                              variants: [LibraryVariant(body: LibraryBody(size: 0x16, full: "1111111111111111", specific: "2222222222222222"),
                                                        module: source)])
        }
        var index = LibraryIndex()
        index.entries[other + "-12345678"] = entry("Another", other)
        index.hold(other, by: other + "-12345678")
        index.entries[other] = entry("Split", other)
        index.hold(other, by: other)
        XCTAssertEqual(index.standing(copy, body: other), .entry(other))
    }

    // MARK: - S3: what cannot be read

    /// A collection deletes what nothing names: it must know everything that names.
    func testACollectionStopsAtWhatItCannotRead() throws {
        try register(copy, "CopyMem")
        let manifest = try put("A", [function(copy)])
        for url in [store.libraryIndexURL, store.manifestURL(try XCTUnwrap(manifest.key))] {
            let whole = try Data(contentsOf: url), objects = store.contents(of: store.objectsURL).count
            try damage(url)
            XCTAssertThrowsError(try store.collectGarbage(dryRun: false))
            XCTAssertEqual(store.contents(of: store.objectsURL).count, objects)
            try whole.write(to: url)
        }
    }

    func testAnUnreadableRegistryIsNotAnEmptyOne() throws {
        try register(copy, "CopyMem")
        try damage(store.libraryIndexURL)
        assertUnreadable("index.json") { _ = try put("A", [function(copy)]) }
    }

    func testAnEntryIsNotTakenWhileAModuleCannotBeRead() throws {
        let manifest = try put("A", [function(copy)])
        try damage(store.objectURL(manifest.artifact.sha256))
        assertUnreadable(module("A").sha256.hex) { try register(copy, "CopyMem") }
    }

    func testAnEntryIsNotTakenWhileAModulesManifestCannotBeRead() throws {
        let manifest = try put("A", [function(copy)])
        try damage(store.manifestURL(try XCTUnwrap(manifest.key)))
        assertUnreadable(module("A").sha256.hex) { try register(copy, "CopyMem") }
    }

    func testAnUnreadableCodeStopsTheWriteThatNeedsIt() throws {
        try register(copy, "CopyMem")
        let digest = try XCTUnwrap(try store.libraryIndex().entries[copy]?.variants.first?.code)
        try damage(store.objectURL(digest))
        assertUnreadable(digest.hex) { _ = try put("A", [function(copy)]) }
    }

    func testTheWriteThatReplacesADamagedAnalysisIsTheRepair() throws {
        let manifest = try put("A", [function(other, name: "Own")])
        try damage(store.manifestURL(try XCTUnwrap(manifest.key)))
        _ = try put("A", [function(other, name: "Again")])
        XCTAssertEqual(try held("A")["name"] as? String, "Again")
    }

    /// The same artifact put again repairs its damaged part, whose name has not changed.
    func testTheSameAnalysisPutAgainRepairsItsDamagedPart() throws {
        let manifest = try put("A", [function(copy), function(other, name: "Own", at: "0x20")])
        let part = try XCTUnwrap(store.parts(of: manifest.artifact.sha256).last)
        try damage(store.objectURL(part))
        XCTAssertThrowsError(try store.object(manifest.artifact.sha256))
        assertUnreadable(module("A").sha256.hex) { try register(copy, "CopyMem") }
        XCTAssertEqual(try put("A", [function(copy), function(other, name: "Own", at: "0x20")]).artifact, manifest.artifact)
        XCTAssertNoThrow(try store.object(manifest.artifact.sha256))
        try register(copy, "CopyMem")
        try assertLink("A", to: copy)
    }

    func testABundleWithTheSameAnalysisRepairsItsDamagedPart() throws {
        let manifest = try put("A", [function(copy), function(other, name: "Own", at: "0x20")])
        let bundle = directory.appendingPathComponent("a.zip")
        try store.exportBundle([try XCTUnwrap(manifest.key)], to: bundle)
        try damage(store.objectURL(try XCTUnwrap(store.parts(of: manifest.artifact.sha256).last)))
        XCTAssertThrowsError(try store.object(manifest.artifact.sha256))
        _ = try store.importBundle(from: bundle)
        XCTAssertNoThrow(try store.object(manifest.artifact.sha256))
        try register(copy, "CopyMem")
        try assertLink("A", to: copy)
    }

    // MARK: - S5: a body taken out stays readable

    private func read(_ name: String) throws -> CodeArtifact.Function {
        let manifest = try XCTUnwrap(try store.analysis(module: module(name).sha256))
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try store.object(manifest.artifact.sha256))
        return try XCTUnwrap(store.throughRegistry(artifact).functions.first)
    }

    func testALinkToATakenOutBodyReadsWithItsText() throws {
        try register(copy, "CopyMem")
        _ = try put("A", [function(copy)])
        try store.changeLibrary(LibraryChange(action: .takeOut, id: copy, body: copy, reason: "wrong"), by: "admin")
        try assertLink("A", to: copy)
        let function = try read("A")
        XCTAssertEqual(function.name, "CopyMem")
        XCTAssertEqual(function.c, "entry text of CopyMem")
        XCTAssertEqual(function.instructions.count, 1)
    }
}
