import Foundation
import XCTest
@testable import CodeAnalysis

/// A library function has no place in a module: what a store keeps of a function
/// is the module's own, or a link with nothing that could describe it.
final class ModuleFormatTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private let module = ModuleIdentity(sha256: SHA256Digest(data: Data("module".utf8)), size: 4, name: "Module",
                                        kind: "pe32", language: "x86:LE:32:default", imageBase: "0x0", phase: nil)
    private let recipe = AnalysisRecipe(id: "code-v10-types2-ghidra-12.2", exporter: 10, ghidra: "12.2",
                                        script: "ExportCode.java", types: nil, passes: nil)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModuleFormatTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func artifact(_ functions: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["script_version": 10, "ghidra": "12.2", "functions": functions],
                                   options: [.sortedKeys])
    }

    private let key = "15-00112233445566aa-0123456789abcdef"

    private func stored(_ functions: [[String: Any]]) throws -> [[String: Any]] {
        let manifest = try store.putAnalysis(module: module, recipe: recipe, artifact: try artifact(functions))
        let raw = try store.object(manifest.artifact.sha256)
        return try XCTUnwrap((JSONSerialization.jsonObject(with: raw) as? [String: Any])?["functions"] as? [[String: Any]])
    }

    private func register() throws {
        let object = try JSONSerialization.data(withJSONObject: ["schema": 1, "name": "CopyMem", "kind": "edk2",
                                                                 "plate": "the entry's"], options: .sortedKeys)
        let parts = key.split(separator: "-").map(String.init)
        _ = try store.putLibraryEntries(module: SHA256Digest(data: Data("source".utf8)), rev: 1, by: "agent", proposals: [
            LibraryProposal(body: LibraryBody(size: 0x15, full: parts[1], specific: parts[2]), name: "CopyMem",
                            kind: "edk2", address: "0x1000", entry: object)
        ])
        // Its code, as a publish teaches it: what links a body to the entry.
        let body = LibraryBody(size: 0x15, full: parts[1], specific: parts[2])
        var teaching = LibraryProposal(body: body, name: "CopyMem", kind: "edk2", address: "0x1000",
                                       entry: Data("{}".utf8), basedOn: key, teachesBytesOnly: true)
        teaching.code = LibraryCode.build(
            function: ["entry": "0x1000", "instructions": [["address": "0x1000", "bytes": "90", "text": "NOP"]]],
            number: { _ in nil }, inImage: { _ in false }, label: { _ in nil })
        _ = try store.putLibraryEntries(module: SHA256Digest(data: Data("source".utf8)), rev: 1, by: "agent",
                                        proposals: [teaching])
    }

    /// What used to say "library" says nothing now: the function is the module's,
    /// and none of those words reaches the disk.
    /// A body's hash leaves out where its calls go: SetMem's wrapper and
    /// ZeroMem's are one body. The code names the callee, and a module's
    /// instructions say which function it calls there.
    func testTheCodeSaysWhatABodyCallsAndWhereAModuleCallsIt() throws {
        func wrapper(at base: UInt64, calling target: UInt64) -> [String: Any] {
            func at(_ offset: UInt64) -> String { String(format: "0x%llX", base + offset) }
            return ["entry": at(0), "instructions": [
                ["address": at(0), "bytes": "48 85 D2", "text": "TEST RDX,RDX", "mnemonic": "TEST"],
                ["address": at(3), "bytes": "75 04", "text": "JNZ \(at(9))", "mnemonic": "JNZ",
                 "references": [["to": at(9), "type": "CONDITIONAL_JUMP"]]],
                ["address": at(5), "bytes": "48 8B C1", "text": "MOV RAX,RCX", "mnemonic": "MOV"],
                ["address": at(8), "bytes": "C3", "text": "RET", "mnemonic": "RET"],
                ["address": at(9), "bytes": "E9 00 00 00 00", "text": "JMP", "mnemonic": "JMP",
                 "references": [["to": String(format: "0x%llX", target), "type": "UNCONDITIONAL_CALL"]]]
            ]]
        }
        let code = try XCTUnwrap(LibraryCode.build(function: wrapper(at: 0xDA40, calling: 0xD100),
                                                   number: { $0 == 0xD100 ? "set-entry" : nil },
                                                   inImage: { _ in false }, label: { _ in nil }))
        XCTAssertEqual(LibraryCode.callees(code: code), ["set-entry"])
        let other = wrapper(at: 0x3400, calling: 0x2E0)
        let targets = try XCTUnwrap(LibraryCode.targets(code: code, instructions: other["instructions"] as! [[String: Any]]))
        XCTAssertEqual(targets["set-entry"].flatMap { CodeAddress(hex: $0)?.value }, 0x2E0,
                       "where the entry calls SetMem's worker, this module calls 0x2E0")
        XCTAssertNil(LibraryCode.targets(code: code, instructions: Array((other["instructions"] as! [[String: Any]]).prefix(4))),
                     "instructions that do not line up say nothing")
    }

    /// A body two entries hold — SetMem and a ZeroMem wrapper, the same bytes
    /// jumping to other workers — is the one whose callees its own calls are,
    /// before any mark says so: the publish that makes the ZeroMem entry
    /// stores the module before the owner marks it (issue df8c0e9c).
    func testAnUnmarkedBodyOfTwoEntriesIsTheOneItCallsLike() throws {
        func wrapper(at base: UInt64, calling target: UInt64) -> [String: Any] {
            func at(_ offset: UInt64) -> String { String(format: "0x%llX", base + offset) }
            return ["entry": at(0), "body": "4-wrapper-same", "instructions": [
                ["address": at(0), "bytes": "48 8B C1", "text": "MOV RAX,RCX", "mnemonic": "MOV"],
                ["address": at(3), "bytes": "E9 00 00 00 00", "text": "JMP", "mnemonic": "JMP",
                 "references": [["to": String(format: "0x%llX", target), "type": "UNCONDITIONAL_JUMP"]]]
            ]]
        }
        func worker(at base: UInt64, _ key: String) -> [String: Any] {
            ["entry": String(format: "0x%llX", base), "body": key,
             "instructions": [["address": String(format: "0x%llX", base), "bytes": "C3", "text": "RET", "mnemonic": "RET"]]]
        }
        func code(_ function: [String: Any], _ number: @escaping (UInt64) -> String?) throws -> Data {
            try XCTUnwrap(LibraryCode.build(function: function, number: number, inImage: { _ in false }, label: { _ in nil }))
        }
        let setCore = try code(worker(at: 0xD100, "5-set-core"), { _ in nil })
        let zeroCore = try code(worker(at: 0x2E0, "5-zero-core"), { _ in nil })
        let setMem = try code(wrapper(at: 0xDA40, calling: 0xD100), { $0 == 0xD100 ? "5-set-core" : nil })
        var index = LibraryIndex()
        func add(_ id: String, _ body: String, code: Data?, callees: [String]?) {
            let parts = body.split(separator: "-")
            index.entries[id] = LibraryIndexEntry(
                version: 1, entry: SHA256Digest(data: Data(id.utf8)), name: id, kind: "edk2",
                source: LibrarySource(module: module.sha256, address: "0x0", rev: 1, by: "agent"),
                variants: [LibraryVariant(body: LibraryBody(size: Int(parts[0], radix: 16)!, full: String(parts[1]),
                                                            specific: String(parts[2])),
                                          module: module.sha256, code: code.map { SHA256Digest(data: $0) }, callees: callees)])
            index.hold(body, by: id)
        }
        add("5-set-core", "5-set-core", code: setCore, callees: [])
        add("5-zero-core", "5-zero-core", code: zeroCore, callees: [])
        add("4-wrapper-same", "4-wrapper-same", code: setMem, callees: nil)
        let zeroMem = LibraryIndex.calleeID(body: "4-wrapper-same", callees: ["5-zero-core"])
        add(zeroMem, "4-wrapper-same", code: nil, callees: ["5-zero-core"])
        let artifact = try JSONSerialization.data(withJSONObject: ["functions": [
            worker(at: 0x2E0, "5-zero-core"), wrapper(at: 0x3400, calling: 0x2E0)
        ]])
        let known = [setCore, zeroCore, setMem].reduce(into: [SHA256Digest: Data]()) { $0[SHA256Digest(data: $1)] = $1 }
        let taught = ModuleFormat.teachings(artifact, index: index, code: known, from: module.sha256)
        XCTAssertEqual(taught.map(\.id), [zeroMem], "the ZeroMem entry learns its code from 0x3400")
        let zeroMemCode = try XCTUnwrap(taught.first?.code)
        index.entries[zeroMem]?.variants[0].code = SHA256Digest(data: zeroMemCode)
        let held = [setCore, zeroCore, setMem, zeroMemCode].reduce(into: [SHA256Digest: Data]()) {
            $0[SHA256Digest(data: $1)] = $1
        }
        let stored = ModuleFormat.stored(artifact, index: index, code: held)
        let rows = try XCTUnwrap((try JSONSerialization.jsonObject(with: stored.artifact) as? [String: Any])?["functions"]
            as? [[String: Any]])
        XCTAssertEqual(rows.first { $0["entry"] as? String == "0x3400" }?["registry"] as? String, zeroMem,
                       "stored as a link to the entry it calls like, not to SetMem")
    }

    /// A thunk stands for its last target wherever a call is compared with an
    /// entry (`Design/TOOL_CONTRACTS.md`, §7.1): a function that reaches its
    /// callee through one, or through two, is the entry's (issue d6ed6516). A
    /// thunk of another function is another callee.
    func testACallThroughAThunkIsACallOfItsTarget() throws {
        func hex(_ at: UInt64) -> String { String(format: "0x%llX", at) }
        func jump(at base: UInt64, to target: UInt64) -> [String: Any] {
            ["address": hex(base), "bytes": "E9 00 00 00 00", "text": "JMP", "mnemonic": "JMP",
             "references": [["to": hex(target), "type": "UNCONDITIONAL_JUMP"]]]
        }
        func thunk(at base: UInt64, to target: UInt64) -> [String: Any] {
            ["entry": hex(base), "thunk": true, "instructions": [jump(at: base, to: target)]]
        }
        func caller(_ target: UInt64) -> [String: Any] {
            ["entry": "0x100", "body": "5-caller-x", "instructions": [jump(at: 0x100, to: target)]]
        }
        func worker(_ base: UInt64, _ key: String) -> [String: Any] {
            ["entry": hex(base), "body": key,
             "instructions": [["address": hex(base), "bytes": "C3", "text": "RET", "mnemonic": "RET"]]]
        }
        let callee = try XCTUnwrap(LibraryCode.build(function: worker(0x200, "5-callee-x"), number: { _ in nil },
                                                     inImage: { _ in false }, label: { _ in nil }))
        let code = try XCTUnwrap(LibraryCode.build(function: caller(0x200), number: { $0 == 0x200 ? "5-callee-x" : nil },
                                                   inImage: { _ in false }, label: { _ in nil }))
        var index = LibraryIndex()
        for (id, code) in [("5-callee-x", callee), ("5-caller-x", code)] {
            let parts = id.split(separator: "-").map(String.init)
            index.entries[id] = LibraryIndexEntry(
                version: 1, entry: SHA256Digest(data: Data(id.utf8)), name: id, kind: "edk2",
                source: LibrarySource(module: module.sha256, address: "0x0", rev: 1, by: "agent"),
                variants: [LibraryVariant(body: LibraryBody(size: 5, full: parts[1], specific: parts[2]),
                                          module: module.sha256, code: SHA256Digest(data: code))])
            index.hold(id, by: id)
        }
        let codes = [SHA256Digest(data: callee): callee, SHA256Digest(data: code): code]
        func entries(_ functions: [[String: Any]]) throws -> [String: String] {
            try ModuleFormat.entries(.init(try artifact(functions)), index: index, code: codes)
        }
        let target = worker(0x200, "5-callee-x")
        XCTAssertEqual(try entries([caller(0x200), target])["0x100"], "5-caller-x", "called directly")
        XCTAssertEqual(try entries([caller(0x300), target, thunk(at: 0x300, to: 0x200)])["0x100"], "5-caller-x")
        XCTAssertEqual(try entries([caller(0x400), target, thunk(at: 0x300, to: 0x200), thunk(at: 0x400, to: 0x300)])["0x100"],
                       "5-caller-x", "through two")
        XCTAssertNil(try entries([caller(0x300), target, worker(0x500, "5-other-x"), thunk(at: 0x300, to: 0x500)])["0x100"],
                     "a thunk of another function")
        XCTAssertNil(try entries([caller(0x300), target, thunk(at: 0x300, to: 0x400), thunk(at: 0x400, to: 0x300)])["0x100"],
                     "thunks of each other lead nowhere")
    }

    func testAWordOfTheOldFormDoesNotReachTheStore() throws {
        let rows = try stored([["entry": "0x10", "name": "Orphan", "c": "void Orphan(void) {}", "body": key,
                                "review_level": "library", "library_kind": "edk2", "copy_free": true, "review_gaps": ["plate"],
                                "library_entry": ["id": key, "version": 1, "state": "conflict", "base": 1]]])
        for word in ["library_kind", "library_entry", "copy_free", "registry"] { XCTAssertNil(rows[0][word], word) }
        XCTAssertEqual(rows[0]["review_level"] as? String, "partial")
        XCTAssertEqual(rows[0]["name"] as? String, "Orphan", "with no entry it is the module's function")
        let read = try XCTUnwrap(try store.artifactToShow(for: try XCTUnwrap(try store.analysis(module: module.sha256)))
            .functions.first)
        XCTAssertNil(read.libraryKind)
        XCTAssertNil(read.libraryEntry)
        XCTAssertNotEqual(read.reviewLevel, .library)
    }

    /// A body the registry holds has no other place: whatever came in, what is
    /// stored has no field that could hold its name or its text.
    func testABodyTheRegistryHoldsIsStoredAsALinkAndNothingElse() throws {
        try register()
        let rows = try stored([["entry": "0x10", "name": "ACopy", "signature": "void ACopy(void)", "c": "copy",
                                "c_spans": [], "c_sites": [], "c_fields": [], "name_source": "USER_DEFINED",
                                "name_reason": "r", "signature_reason": "r", "custom_storage": true,
                                "review_level": "full", "review_gaps": [], "body": key, "callers": ["0x100"],
                                "callees": [], "instructions": [["address": "0x10", "bytes": "90", "text": "NOP"]],
                                "something_later": "x"]])
        XCTAssertEqual(rows[0].keys.sorted(), ["body", "callees", "callers", "entry", "registry"])
        XCTAssertEqual(rows[0]["registry"] as? String, key)
    }

    /// A reader cannot take a description from a link, whatever a file holds.
    func testALinkDecodesWithNoDescription() throws {
        let data = try artifact([["entry": "0x10", "registry": key, "name": "Smuggled", "signature": "void Smuggled(void)",
                                  "c": "smuggled", "review_level": "full", "review_gaps": ["plate"],
                                  "instructions": [["address": "0x10", "bytes": "90", "text": "NOP"]]]])
        let read = try XCTUnwrap(try JSONDecoder().decode(CodeArtifact.self, from: data).functions.first)
        XCTAssertEqual(read.registryNumber, key)
        XCTAssertNil(read.c)
        XCTAssertNil(read.signature)
        XCTAssertNil(read.reviewLevel)
        XCTAssertEqual(read.reviewGaps, [])
        XCTAssertFalse(read.name.contains("Smuggled"))
    }

    /// A new entry leaves no text behind: every module holding the body links at
    /// once, its artifact and its review both, and a count of the store says so.
    func testANewEntryRewritesEveryModuleHoldingItsBody() throws {
        let review = try JSONSerialization.data(withJSONObject: [
            "functions": ["0x10": ["name": "Holder"], "0x20": ["name": "Own"]],
            "comments": [["address": "0x10", "text": "held"], ["address": "0x20", "text": "own"]]
        ], options: .sortedKeys)
        let reading = AnalysisReading(project: "p", rev: 1, review: try store.putObject(review))
        let raw = try artifact([
            ["entry": "0x10", "name": "Holder", "c": "text of it", "body": key, "instructions": [["address": "0x10", "bytes": "90", "text": "NOP"]]],
            ["entry": "0x20", "name": "Own", "c": "own text", "body": "15-1111111111111111-2222222222222222",
             "instructions": [["address": "0x20", "text": "NOP"]]]
        ])
        let before = try store.putAnalysis(module: module, recipe: recipe, artifact: raw, reading: reading)
        XCTAssertEqual(try store.libraryHoldings().first?.links, 0)
        try register()
        let after = try XCTUnwrap(try store.analysis(module: module.sha256))
        XCTAssertNotEqual(after.artifact.sha256, before.artifact.sha256)
        XCTAssertEqual(after.relinkedFrom, before.artifact.sha256, "still that publish, for the next to replace")
        let text = String(decoding: try store.object(after.artifact.sha256), as: UTF8.self)
        XCTAssertFalse(text.contains("text of it"))
        XCTAssertFalse(text.contains("Holder"))
        XCTAssertTrue(text.contains("own text"), "a function of the module stays")
        let document = String(decoding: try store.object(try XCTUnwrap(after.reading?.review)), as: UTF8.self)
        XCTAssertFalse(document.contains("Holder"))
        XCTAssertFalse(document.contains("held"))
        XCTAssertTrue(document.contains("own"))
        XCTAssertEqual(after.reading?.rev, 1)
        let held = try XCTUnwrap(try store.libraryHoldings().first)
        XCTAssertEqual(held.links, 1)
        XCTAssertEqual(held.ownBodiesInRegistry, 0)
        XCTAssertEqual(held.outOfFormat, 0)
        XCTAssertEqual(try store.relinkModules(dryRun: true), [], "nothing left to rewrite")
    }

    /// The walk over a store written in the old form: a count before, a rewrite, a count after.
    func testOneRelinkBringsAnOldStoreToTheFormat() throws {
        try register()
        // Written past the door, as files from before it are.
        let old = try artifact([["entry": "0x10", "name": "Old", "c": "old text", "body": key, "copy_free": true,
                                 "library_kind": "edk2", "review_level": "library",
                                 "library_entry": ["id": key, "version": 1, "state": "entry"]]])
        let digest = try store.putObject(old)
        let manifest = AnalysisManifest(module: module, recipe: recipe,
                                        artifact: AnalysisArtifact(sha256: digest, size: old.count, mediaType: "application/json"),
                                        analyzedAt: "2026-11-01T00:00:00Z", stats: ArtifactStats.count(in: old))
        let url = store.manifestURL(try XCTUnwrap(manifest.key))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: url)
        let found = try XCTUnwrap(try store.libraryHoldings().first)
        XCTAssertEqual(found.ownBodiesInRegistry, 1)
        XCTAssertEqual(found.outOfFormat, 1)
        XCTAssertEqual(try store.relinkModules(dryRun: true).count, 1)
        XCTAssertEqual(try store.analysis(module: module.sha256)?.artifact.sha256, digest, "a dry run writes nothing")
        XCTAssertEqual(try store.relinkModules().count, 1)
        let now = try XCTUnwrap(try store.libraryHoldings().first)
        XCTAssertEqual([now.links, now.ownBodiesInRegistry, now.outOfFormat], [1, 0, 0])
        XCTAssertTrue(store.hasObject(digest), "the old object stays: the way back")
    }

    /// An analysis put in the store as it is, past `stored`: how files written
    /// before a rule reach it.
    @discardableResult
    private func written(_ functions: [[String: Any]]) throws -> SHA256Digest {
        let old = try artifact(functions)
        let digest = try store.putObject(old)
        let manifest = AnalysisManifest(module: module, recipe: recipe,
                                        artifact: AnalysisArtifact(sha256: digest, size: old.count, mediaType: "application/json"),
                                        analyzedAt: "2026-11-01T00:00:00Z", stats: ArtifactStats.count(in: old))
        let url = store.manifestURL(try XCTUnwrap(manifest.key))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: url)
        return digest
    }

    private func storedNow() throws -> [String: [String: Any]] {
        let raw = try store.object(try XCTUnwrap(try store.analysis(module: module.sha256)).artifact.sha256)
        let functions = try XCTUnwrap((JSONSerialization.jsonObject(with: raw) as? [String: Any])?["functions"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: functions.map { ($0["name"] as? String ?? "", $0) })
    }

    /// A function that stops being library code says what a reader can find of
    /// its review: the older form's "library" judged nothing where there is no C,
    /// and a thunk has no body of its own.
    func testAFunctionThatIsTheModulesAgainIsGradedByWhatIsStored() throws {
        let rows = try stored([
            ["entry": "0x10", "name": "FUN_00000010", "name_source": "DEFAULT", "body": "1f-aa-bb", "copy_free": true,
             "review_level": "library", "review_gaps": [String](), "library_entry": ["id": "1f-aa-bb", "state": "entry"]],
            ["entry": "0x20", "name": "StrCmp", "name_source": "DEFAULT", "thunk": true, "library_kind": "edk2",
             "review_level": "library", "review_gaps": [String]()],
            ["entry": "0x30", "name": "Reviewed", "name_source": "USER_DEFINED", "c": "int Reviewed(void) {}",
             "library_kind": "edk2", "review_level": "library", "review_gaps": [String]()],
            ["entry": "0x40", "name": "Named", "name_source": "USER_DEFINED", "library_kind": "edk2",
             "review_level": "library", "review_gaps": ["params"]]
        ])
        let by = Dictionary(uniqueKeysWithValues: rows.map { ($0["entry"] as? String ?? "", $0) })
        XCTAssertEqual(by["0x10"]?["review_level"] as? String, "decompiled")
        XCTAssertEqual(by["0x10"]?["review_gaps"] as? [String], ["name", "plate", "comments", "c"])
        XCTAssertEqual(by["0x20"]?["review_level"] as? String, "no_body")
        XCTAssertEqual(by["0x20"]?["review_gaps"] as? [String], [])
        XCTAssertEqual(by["0x30"]?["review_level"] as? String, "full", "the exporter's verdict over its C stays")
        XCTAssertEqual(by["0x40"]?["review_level"] as? String, "partial")
        XCTAssertEqual(by["0x40"]?["review_gaps"] as? [String], ["plate", "comments", "params", "c"])
    }

    /// A level an earlier walk wrote wrong is put right by the next one, and
    /// only that changes.
    func testAFullWithNoCIsPutRightByTheNextRelink() throws {
        let digest = try written([
            ["entry": "0x10", "name": "FUN_00000010", "name_source": "DEFAULT", "review_level": "full", "review_gaps": [String]()],
            ["entry": "0x20", "name": "StrCmp", "thunk": true, "review_level": "full", "review_gaps": [String]()],
            ["entry": "0x30", "name": "Reviewed", "name_source": "USER_DEFINED", "c": "text", "review_level": "full",
             "review_gaps": [String]()],
            // An older exporter's thunk, which wrote no level at all: left as it is.
            ["entry": "0x40", "name": "Jump", "thunk": true]
        ])
        XCTAssertEqual(try store.relinkModules().count, 1)
        let now = try storedNow()
        XCTAssertEqual(now["FUN_00000010"]?["review_level"] as? String, "decompiled")
        XCTAssertEqual(now["StrCmp"]?["review_level"] as? String, "no_body")
        XCTAssertEqual(now["Reviewed"]?["review_level"] as? String, "full")
        XCTAssertEqual(now["Reviewed"]?["c"] as? String, "text")
        XCTAssertNil(now["Jump"]?["review_level"])
        XCTAssertNil(now["Jump"]?["review_gaps"])
        XCTAssertEqual(try store.analysis(module: module.sha256)?.relinkedFrom, digest)
        XCTAssertEqual(try store.relinkModules(dryRun: true), [], "a second walk finds nothing")
    }

    /// The count of library code left in modules counts what the store would
    /// link, not bytes: the same bytes with code of the module's own are the
    /// module's function.
    func testTheCountLeavesOutAFunctionWhoseCodeIsTheModules() throws {
        try register()
        try written([["entry": "0x10", "name": "Own", "name_source": "USER_DEFINED", "c": "own", "body": key,
                      "review_level": "full", "review_gaps": [String](),
                      "instructions": [["address": "0x10", "bytes": "91", "text": "XCHG"]]]])
        let mine = try XCTUnwrap(try store.libraryHoldings().first)
        XCTAssertEqual(mine.ownBodiesInRegistry, 0, "its code does not bind: the module's")
        XCTAssertEqual(try store.relinkModules(dryRun: true), [], "and the store would not link it")
        try written([["entry": "0x10", "name": "Copy", "name_source": "USER_DEFINED", "c": "copy", "body": key,
                      "review_level": "full", "review_gaps": [String](),
                      "instructions": [["address": "0x10", "bytes": "90", "text": "NOP"]]]])
        XCTAssertEqual(try store.libraryHoldings().first?.ownBodiesInRegistry, 1, "the entry's code: a link to make")
    }

    func testARefusalNamesEachFunction() throws {
        var result = LibraryWriteResult()
        result.notLibrary = [.init(address: "0x20", name: "Reader", body: "b", why: "data", data: ["0x900"]),
                             .init(address: "0x30", name: "Caller", body: "c", why: "callee", callees: ["Own"])]
        let refusal = try XCTUnwrap(LibraryRefusal.refusal(LibraryRefusal.rows(of: result)))
        for said in ["Reader at 0x20", "0x900", "Caller at 0x30", "Own", "Nothing was stored"] {
            XCTAssertTrue(refusal.contains(said), refusal)
        }
        XCTAssertNil(LibraryRefusal.refusal(LibraryRefusal.rows(of: LibraryWriteResult())))
    }

    private func manifest(project: String?, rev: Int = 1, at: String, recipe: String) -> AnalysisManifest {
        let digest = SHA256Digest(data: Data("\(project ?? "")\(at)".utf8))
        return AnalysisManifest(
            module: module, recipe: AnalysisRecipe(id: recipe, exporter: 10, ghidra: "12.2", script: "ExportCode.java",
                                                   types: nil, passes: nil),
            artifact: AnalysisArtifact(sha256: digest, size: 1, mediaType: "application/json"),
            source: SourceIdentity(), analyzedAt: at, stats: AnalysisStats(),
            reading: project.map { AnalysisReading(project: $0, rev: rev, review: digest, description: nil) })
    }

    /// A module has one history: a reader is shown every analysis the store
    /// holds, whatever project an older build named its reading by, and a saved
    /// session follows to the later revision.
    func testEveryAnalysisIsShownAndASessionFollowsTheLaterRevision() {
        let old = manifest(project: "old", rev: 2, at: "2026-01-01T00:00:00Z", recipe: "code-v5")
        let later = manifest(project: "later", rev: 3, at: "2026-11-05T00:00:00Z", recipe: "code-v10")
        let index = CodeAnalysisIndex(manifests: [old, later])
        XCTAssertEqual(Set(index.manifests(for: module.sha256).map(\.recipe.id)), ["code-v5", "code-v10"])
        XCTAssertEqual(index.latestReading(of: old).recipe.id, "code-v10")
    }

    func testAMechanicalRunDoesNotHideAReviewAndOneProjectKeepsItsRecipes() {
        let review = manifest(project: "one", at: "2026-01-01T00:00:00Z", recipe: "code-v5")
        let run = manifest(project: nil, at: "2026-11-05T00:00:00Z", recipe: "code-v10")
        XCTAssertEqual(CodeAnalysisIndex(manifests: [review, run]).manifests(for: module.sha256).count, 2)
        let next = manifest(project: "one", rev: 2, at: "2026-11-05T00:00:00Z", recipe: "code-v10")
        XCTAssertEqual(CodeAnalysisIndex(manifests: [review, next]).manifests(for: module.sha256).count, 2)
    }
}
