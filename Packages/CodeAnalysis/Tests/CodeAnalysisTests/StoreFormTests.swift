import Foundation
import XCTest
@testable import CodeAnalysis

/// `Design/TOOL_CONTRACTS.md` §7.7, S6: a build writes only a store of its own
/// form, and the one walk brings an earlier store to it or changes nothing.
final class StoreFormTests: XCTestCase {
    private var root: URL!
    private var store: ContentStore!
    private let recipe = AnalysisRecipe(id: "code-v10-types2-ghidra-12.2", exporter: 10, ghidra: "12.2", script: "ExportCode.java")
    private let body = LibraryBody(size: 0x15, full: "00112233445566aa", specific: "0123456789abcdef")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("StoreFormTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: root)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var formURL: URL { root.appendingPathComponent("store.json") }

    private func module(_ name: String) -> ModuleIdentity {
        ModuleIdentity(sha256: SHA256Digest(data: Data(name.utf8)), size: 4, name: name, kind: "pe32", language: "x86:LE:32:default")
    }

    private func artifact(_ function: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["script_version": 10, "ghidra": "12.2", "functions": [function]], options: .sortedKeys)
    }

    private var text: [String: Any] {
        ["entry": "0x10", "name": "Copy", "name_source": "USER_DEFINED", "c": "its text", "body": body.key,
         "instructions": [["address": "0x10", "bytes": "90", "text": "NOP"]]]
    }

    /// The files of a store as a build before the form left them: the entry
    /// without its code, and each module's function as given.
    private func earlier(_ functions: [String: [String: Any]]) throws {
        var index = LibraryIndex()
        let review = try store.putObject(Data(#"{"schema":1,"name":"CopyMem","kind":"edk2"}"#.utf8))
        index.entries[body.key] = LibraryIndexEntry(
            version: 1, entry: review, name: "CopyMem", kind: "edk2",
            source: LibrarySource(module: module("A").sha256, address: "0x10", rev: 1, by: "agent"),
            variants: [LibraryVariant(body: body, module: module("A").sha256)])
        index.hold(body.key, by: body.key)
        try store.seedIndex(index)
        for (name, function) in functions {
            let data = try artifact(function), digest = try store.putObject(data)
            let manifest = AnalysisManifest(module: module(name), recipe: recipe,
                                            artifact: AnalysisArtifact(sha256: digest, size: data.count, mediaType: "application/json"),
                                            analyzedAt: "2026-11-01T00:00:00Z", stats: ArtifactStats.count(in: data))
            try store.placeFile(try store.encoder.encode(manifest), at: store.manifestURL(try XCTUnwrap(manifest.key)))
        }
        try Data(#"{"id":"the-store","schema":1}"#.utf8).write(to: formURL)
        try FileManager.default.removeItem(at: store.earlierLockURL)
        try Data().write(to: store.earlierLockURL)
    }

    private func files() throws -> [String: Data] {
        var found: [String: Data] = [:]
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            found[url.path] = try Data(contentsOf: url)
        }
        return found
    }

    func testANewStoreIsOfTheFormFromItsFirstWrite() throws {
        try store.putAnalysis(module: module("A"), recipe: recipe, artifact: try artifact(text))
        XCTAssertEqual(try store.form(), 2)
        XCTAssertTrue(String(decoding: try Data(contentsOf: formURL), as: UTF8.self).contains("2"))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.earlierLockURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, "a build before the form cannot take its lock")
        XCTAssertEqual(try store.identity(), try ContentStore(root: root).identity())
    }

    func testAStoreOfAnotherFormIsReadAndNotWritten() throws {
        try earlier(["A": text])
        for form in [1, 3] {
            try Data(#"{"id":"the-store","schema":\#(form)}"#.utf8).write(to: formURL)
            let before = try files()
            XCTAssertThrowsError(try store.putAnalysis(module: module("B"), recipe: recipe, artifact: try artifact(text)))
            XCTAssertEqual(try files().filter { !$0.key.hasSuffix(".store-lock") }, before.filter { !$0.key.hasSuffix(".store-lock") })
            XCTAssertNotNil(try store.analysis(module: module("A").sha256))
            XCTAssertEqual(try store.identity(), "the-store")
        }
        try FileManager.default.removeItem(at: formURL)
        XCTAssertEqual(try store.form(), 1, "no store.json, and not empty")
    }

    func testAnUnreadableFormIsAnErrorNotANewStore() throws {
        try store.putAnalysis(module: module("A"), recipe: recipe, artifact: try artifact(text))
        try Data("{".utf8).write(to: formURL)
        XCTAssertThrowsError(try store.identity())
        XCTAssertThrowsError(try store.putAnalysis(module: module("B"), recipe: recipe, artifact: try artifact(text)))
        XCTAssertEqual(try Data(contentsOf: formURL), Data("{".utf8))
    }

    /// The code from the module that has it, the copies into links, the form last.
    func testTheWalkBringsAnEarlierStoreToTheForm() throws {
        try earlier(["A": text, "B": text])
        let before = try files()
        let plan = try store.raiseForm(apply: false)
        XCTAssertEqual([plan.analyses, plan.learned, plan.relinked.count, plan.links], [2, 1, 2, 2])
        XCTAssertEqual(plan.hindrances, [])
        XCTAssertFalse(plan.applied)
        XCTAssertEqual(try files(), before, "a dry run writes nothing")

        let done = try store.raiseForm(apply: true)
        XCTAssertTrue(done.applied)
        XCTAssertEqual(try store.form(), 2)
        XCTAssertEqual(try store.identity(), "the-store", "it is the same store")
        XCTAssertEqual(try store.entriesWithoutCode().count, 0)
        for name in ["A", "B"] {
            let raw = try store.object(try XCTUnwrap(try store.analysis(module: module(name).sha256)).artifact.sha256)
            XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("its text"), name)
        }
        XCTAssertEqual(try store.journals().count, 0)
        XCTAssertFalse(try store.raiseForm(apply: true).applied, "a second walk has nothing to do")
        try store.putAnalysis(module: module("C"), recipe: recipe, artifact: try artifact(text))
    }

    /// A link to nothing and an entry nobody has the code of: both named, nothing written.
    func testTheWalkStopsAtWhatItCannotDecide() throws {
        try earlier(["A": ["entry": "0x20", "registry": "16-1111111111111111-2222222222222222",
                           "body": "16-1111111111111111-2222222222222222"]])
        let found = try store.raiseForm(apply: true)
        XCTAssertEqual(found.hindrances.map(\.kind), ["code", "link"])
        XCTAssertEqual(found.hindrances.last?.address, "0x20")
        XCTAssertFalse(found.applied)
        XCTAssertEqual(try store.form(), 1)
        // What is named is put right with the build before, which has to write.
        var isDirectory: ObjCBool = true
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.earlierLockURL.path, isDirectory: &isDirectory))
        XCTAssertFalse(isDirectory.boolValue, "the lock the build before takes")
    }

    func testAWalkStoppedByAnErrorLeavesTheEarlierBuildItsLock() throws {
        try earlier(["A": text, "B": text])
        let broken = try XCTUnwrap(try store.analysis(module: module("B").sha256))
        try Data("damaged".utf8).write(to: store.objectURL(broken.artifact.sha256))
        XCTAssertThrowsError(try store.raiseForm(apply: true))
        var isDirectory: ObjCBool = true
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.earlierLockURL.path, isDirectory: &isDirectory))
        XCTAssertFalse(isDirectory.boolValue)
        XCTAssertEqual(try store.form(), 1)
    }

    func testTheWalkRefusesAnOpenPublishAndLeavesTheEarlierBuildItsLock() throws {
        try earlier(["A": text])
        try Data("{}".utf8).write(to: { try FileManager.default.createDirectory(at: store.journalURL, withIntermediateDirectories: true)
            return store.journalURL.appendingPathComponent("20261223-a-publish.json") }())
        XCTAssertThrowsError(try store.raiseForm(apply: true)) { XCTAssertTrue("\($0)".contains("a-publish"), "\($0)") }
        var isDirectory: ObjCBool = true
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.earlierLockURL.path, isDirectory: &isDirectory))
        XCTAssertFalse(isDirectory.boolValue)
    }

    func testAnEntryWithoutItsCodeIsNotCommitted() throws {
        let entry = Data(#"{"schema":1,"name":"CopyMem","kind":"edk2"}"#.utf8)
        XCTAssertThrowsError(try store.putLibraryEntries(module: module("A").sha256, rev: 1, by: "agent", proposals: [
            LibraryProposal(body: body, name: "CopyMem", kind: "edk2", address: "0x10", entry: entry)])) {
            XCTAssertTrue("\($0)".contains("CopyMem"), "\($0)")
        }
        XCTAssertEqual(try store.libraryIndex().entries.count, 0)
    }
}
