import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The server's republish (`Design/TOOL_CONTRACTS.md` §8.5): what counts as
/// a change besides the C (P13), in memory; and with Ghidra and
/// `GHIDRA_TYPE_MODULE`, a module the job leaves alone (P14) and one whose
/// export the store already has, which makes no revision and is given back
/// (P13, P15). That a module whose C alone moved is published is shown on a
/// copy of the server's data: a test cannot make this Ghidra print other C.
final class GhidraHostRepublishTests: XCTestCase {
    private var directory: URL?
    private var host: GhidraHost?
    private var module: SHA256Digest?

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func function(_ entry: String, _ name: String, c: String, level: String = "full",
                          signature: String = "void f(void)") -> [String: Any] {
        ["entry": entry, "name": name, "c": c, "c_spans": [[0, 4, "keyword"]], "review_level": level,
         "review_gaps": [], "signature": signature, "callers": [], "callees": []]
    }

    private func artifact(_ functions: [[String: Any]], types: [[String: Any]] = [],
                          decompiler: String = "stack-params-1") -> [String: Any] {
        ["script_version": 14, "ghidra": "12.2", "decompiler_patch": decompiler, "functions": functions,
         "types": types, "strings": [["address": "0x10", "value": "Hello"]]]
    }

    // MARK: - P13, in memory

    func testOnlyTheCAndItsLevelsMovedIsNoDifference() {
        let old = artifact([function("0x100", "Entry", c: "if (a) {\n}\nelse {\n}", level: "partial")])
        let new = artifact([function("0x100", "Entry", c: "if (a) {\n} else {\n}", level: "full")],
                           decompiler: "stack-params-1+brace-else-1")
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new), [])
    }

    /// Coder2's review of 13c35425: a link gives the function its entry's
    /// signature, and a type that signature names enters the program with it.
    func testATypeALinkedSignatureBringsIsNoDifference() {
        let old: [String: Any] = ["types": [["path": "/A.h/OLD", "name": "OLD", "c": "typedef int OLD;"]],
                                  "functions": [["entry": "0x100", "name": "FUN_00000100", "signature": "void FUN_00000100(void)"]]]
        let new: [String: Any] = ["types": [["path": "/A.h/OLD", "name": "OLD", "c": "typedef int OLD;"],
                                            ["path": "/Hob.h/EFI_HOB_HANDOFF", "name": "EFI_HOB_HANDOFF", "c": "typedef struct {int a;} EFI_HOB_HANDOFF;"]],
                                  "functions": [["entry": "0x100", "name": "GetHobList", "signature": "EFI_HOB_HANDOFF * GetHobList(void)"]]]
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new, linked: ["0x100"]), [])
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new),
                       ["type /Hob.h/EFI_HOB_HANDOFF is new", "function FUN_00000100 is named GetHobList",
                        "function GetHobList: signature differ"])
    }

    /// Coder2's review of 13c35425: a linked function's comments are its whole
    /// body's, a second piece of it included, not entry plus size.
    func testCommentsAnywhereInALinkedBodyAreNoDifference() {
        let artifact: [String: Any] = ["functions": [["entry": "0x100", "size": 4, "instructions": [
            ["address": "0x100"], ["address": "0x102"], ["address": "0x900"]]]]]
        let body = GhidraHost.body(of: ["0x100"], in: artifact)
        let old: [String: Any] = ["functions": [:], "comments": [["address": "0x900", "kind": "eol", "text": "own"]]]
        let new: [String: Any] = ["functions": [:], "comments": [["address": "0x900", "kind": "eol", "text": "entry's"]]]
        XCTAssertEqual(GhidraHost.reviewDifferences(old: old, new: new, within: body), [])
        XCTAssertEqual(GhidraHost.reviewDifferences(old: old, new: new), ["comments at 0x900 differ"])
    }

    func testAFunctionReviewedFullerThanItsEntryStaysTheModules() {
        XCTAssertTrue(GhidraHost.fullerThanEntry(name: "Reviewed", own: [], entry: ["comments"]))
        XCTAssertTrue(GhidraHost.fullerThanEntry(name: "Reviewed", own: ["locals"], entry: ["plate", "locals"]))
        XCTAssertFalse(GhidraHost.fullerThanEntry(name: "Reviewed", own: ["plate", "locals"], entry: ["locals"]))
        XCTAssertFalse(GhidraHost.fullerThanEntry(name: "Reviewed", own: ["plate"], entry: []), "a full entry is never thinner")
        XCTAssertFalse(GhidraHost.fullerThanEntry(name: "Reviewed", own: nil, entry: ["plate"]), "a function never graded")
        XCTAssertFalse(GhidraHost.fullerThanEntry(name: "Reviewed", own: ["name"], entry: ["plate", "comments"]),
                       "an unnamed function is not fuller than an entry without a plate")
        XCTAssertFalse(GhidraHost.fullerThanEntry(name: "FUN_09a869bf", own: [], entry: ["comments"]),
                       "a function never named was never reviewed, even when an older analysis wrote no gaps")
    }

    func testWhatAnOlderExporterDidNotWriteIsNoDifference() {
        var old = artifact([function("0x100", "Entry", c: "a")])
        old["types"] = nil
        var new = artifact([function("0x100", "Entry", c: "a")], types: [["name": "HEADER", "kind": "struct", "c": "x"]])
        var functions = new["functions"] as? [[String: Any]] ?? []
        functions[0]["globals"] = [["address": "0x500", "type": "UINT32"]]
        new["functions"] = functions
        new["port_writes"] = [["address": "0x104", "port": "0x80"]]
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new), [])
        // Written before and changed since: a difference.
        var both = old
        var had = both["functions"] as? [[String: Any]] ?? []
        had[0]["globals"] = [["address": "0x500", "type": "UINT8"]]
        both["functions"] = had
        XCTAssertEqual(GhidraHost.artifactDifferences(old: both, new: new), ["function Entry: globals differ"])
    }

    func testAFieldsTypeWrittenOutNowIsNoDifference() {
        let services: [String: Any] = ["name": "EFI_PEI_SERVICES", "path": "/PiPeiCis.h/EFI_PEI_SERVICES", "kind": "struct",
                                       "c": "struct EFI_PEI_SERVICES { EFI_TABLE_HEADER Hdr; };"]
        let header: [String: Any] = ["name": "EFI_TABLE_HEADER", "path": "/UefiMultiPhase.h/EFI_TABLE_HEADER",
                                     "kind": "struct", "c": "struct EFI_TABLE_HEADER { UINT64 Signature; };"]
        let other: [String: Any] = ["name": "EFI_TABLE", "path": "/EFI_TABLE", "kind": "struct", "c": "struct EFI_TABLE { };"]
        XCTAssertEqual(GhidraHost.typeDifferences(old: [services], new: [services, header]), [])
        XCTAssertEqual(GhidraHost.typeDifferences(old: [services], new: [services, other]), ["type /EFI_TABLE is new"],
                       "named only as part of another identifier")
    }

    func testATypeTheFunctionsAlreadyUsedWrittenOutNowIsNoDifference() {
        let old = artifact([function("0x100", "Entry", c: "BOOLEAN Found = FALSE;", signature: "EFI_STATUS Entry(EFI_GUID *Guid)")])
        let guid: [String: Any] = ["name": "EFI_GUID", "path": "/UefiBaseType.h/EFI_GUID", "kind": "struct", "c": "struct EFI_GUID { };"]
        let boolean: [String: Any] = ["name": "BOOLEAN", "path": "/ProcessorBind.h/BOOLEAN", "kind": "typedef", "c": "typedef UINT8 BOOLEAN;"]
        let other: [String: Any] = ["name": "EFI_TIME", "path": "/EFI_TIME", "kind": "struct", "c": "struct EFI_TIME { };"]
        let new = artifact([function("0x100", "Entry", c: "BOOLEAN Found = FALSE;", signature: "EFI_STATUS Entry(EFI_GUID *Guid)")],
                           types: [guid, boolean, other])
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new), ["type /EFI_TIME is new"])
    }

    func testATypeTheDataUsedAndTheTypesItNamesAreNoDifference() {
        var old = artifact([])
        old["symbols"] = [["address": "0x500", "name": "mDescriptor", "type": "EFI_PEI_PPI_DESCRIPTOR"]]
        let descriptor: [String: Any] = ["name": "EFI_PEI_PPI_DESCRIPTOR", "path": "/PiPeiCis.h/EFI_PEI_PPI_DESCRIPTOR",
                                         "kind": "struct", "c": "struct EFI_PEI_PPI_DESCRIPTOR { EFI_GUID *Guid; };"]
        let guid: [String: Any] = ["name": "EFI_GUID", "path": "/UefiBaseType.h/EFI_GUID", "kind": "struct", "c": "struct EFI_GUID { };"]
        var new = artifact([], types: [guid, descriptor])
        new["symbols"] = old["symbols"]
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new), [])
    }

    func testANameASignatureOrAFunctionIsADifference() {
        let old = artifact([function("0x100", "Entry", c: "a"), function("0x200", "Helper", c: "b")])
        let new = artifact([function("0x100", "EntryPoint", c: "a", signature: "int f(void)"),
                            function("0x300", "Other", c: "c")])
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: new), [
            "function Entry is named EntryPoint",
            "function EntryPoint: signature differ",
            "function Helper is gone",
            "function Other is new"])
    }

    func testATypeMovedOnlyInItsWhiteSpaceIsNoDifference() {
        let type: (String) -> [String: Any] = { c in ["name": "HEADER", "kind": "struct", "size": 8, "c": c] }
        let old = artifact([], types: [type("struct HEADER {\n  int A;\n};")])
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: artifact([], types: [type("struct HEADER\n{\n    int A;\n};")])), [])
        XCTAssertEqual(GhidraHost.artifactDifferences(old: old, new: artifact([], types: [type("struct HEADER {\n  long A;\n};")])),
                       ["type HEADER differs"])
    }

    func testAnyOtherPartOfTheArtifactIsADifference() {
        var new = artifact([])
        new["strings"] = [["address": "0x10", "value": "Hello!"]]
        XCTAssertEqual(GhidraHost.artifactDifferences(old: artifact([]), new: new), ["`strings` differs"])
    }

    func testAPlateOrACommentIsADifference() {
        let old: [String: Any] = ["functions": ["0x100": ["plate": "Starts it."]],
                                  "comments": [["address": "0x104", "kind": "eol", "text": "port 0x80"]]]
        let new: [String: Any] = ["functions": ["0x100": ["plate": "Starts the module."]],
                                  "comments": [["address": "0x104", "kind": "eol", "text": "POST code"]]]
        XCTAssertEqual(GhidraHost.reviewDifferences(old: old, new: old), [])
        XCTAssertEqual(GhidraHost.reviewDifferences(old: old, new: new), [
            "the review of the function at 0x100 differs", "comments at 0x104 differ"])
    }

    // MARK: - P13–P15, with Ghidra

    private func reviewedModule() async throws -> (GhidraHost, SHA256Digest) {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostRepublishTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "agent",
                                                   leasesFile: directory.appendingPathComponent("store/private/leases.json")),
                              writer: store)
        let module = SHA256Digest(data: image)
        self.host = host
        self.module = module
        _ = try await host.createCached(module: image, name: "Module")
        try await host.take(module)
        let functions = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/functions?limit=1"))
        let entry = try XCTUnwrap(((functions as? [String: Any])?["functions"] as? [[String: Any]])?.first?["entry"] as? String)
        _ = try await host.write(module, "/v1/set/comment", body: try JSONSerialization.data(withJSONObject: [
            "address": entry, "kind": "plate", "text": "What the review wrote."]))
        let published = try await host.release(module, by: "agent")
        XCTAssertNotNil(published?.manifest.reading?.rev, "the review is published")
        return (host, module)
    }

    func testAModuleInWorkIsSkippedAndAnExportTheStoreHasMakesNoRevision() async throws {
        let (host, module) = try await reviewedModule()
        let before = try await host.writer.latestRevision(module: module)?.rev

        try await host.take(module)
        let held = await host.republish([module], by: "test")
        XCTAssertEqual(held.map(\.outcome), ["skipped"])
        XCTAssertEqual(held.first?.reasons, ["in work by agent"])
        let kept = await host.workLease(module)
        XCTAssertEqual(kept?.holder, "agent", "the holder keeps it")
        _ = try await host.release(module, by: "agent")

        let rows = await host.republish([module], by: "test")
        XCTAssertEqual(rows.map(\.outcome), ["unchanged"], "\(rows)")
        let lease = await host.workLease(module)
        XCTAssertNil(lease, "given back")
        let after = try await host.writer.latestRevision(module: module)?.rev
        XCTAssertEqual(after, before, "no revision")
    }

    /// The registry gains an entry for a body of a reviewed module after its
    /// last publish: the job links it, as any publish does, and publishes (P13;
    /// the person's decision of 2026-12-19, after PeiCore stayed as it was).
    func testALinkTheRegistryGainedIsMadeAndPublished() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostRepublishTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "agent",
                                                   leasesFile: directory.appendingPathComponent("store/private/leases.json")),
                              writer: store)
        self.host = host
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let first = SHA256Digest(data: images[0]), other = SHA256Digest(data: images[1])
        defer { Task { await host.stop(first); await host.stop(other) } }
        func body(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        func copyGuid(in module: SHA256Digest) async throws -> String {
            let list = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/functions")) as? [String: Any]
            let functions = list?["functions"] as? [[String: Any]] ?? []
            return try XCTUnwrap(functions.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        }

        // The other module reviewed and published while the registry is empty.
        _ = try await host.createCached(module: images[1], name: "Other")
        try await host.take(other)
        let theirs = try await copyGuid(in: other)
        _ = try await host.write(other, "/v1/set/comment", body: body([
            "address": theirs, "kind": "eol", "text": "the other review's"]))
        _ = try await host.release(other, by: "agent")
        let before = try await host.writer.latestRevision(module: other)?.rev

        // Then the first module gives the registry CopyGuid.
        _ = try await host.createCached(module: images[0], name: "Reviewed")
        try await host.take(first)
        let entry = try await copyGuid(in: first)
        _ = try await host.write(first, "/v1/set/signature", body: body([
            "address": entry, "signature": "EFI_GUID * CopyGuid(EFI_GUID * DestinationGuid, EFI_GUID * SourceGuid)",
            "storage": ["ECX:4", "EDX:4"], "by": "agent", "reason": "EDK2 BaseLib CopyGuid"]))
        _ = try await host.write(first, "/v1/set/comment", body: body([
            "address": entry, "kind": "plate", "text": "EDK2 BaseLib CopyGuid: four dword moves."]))
        _ = try await host.library(first, .init(action: .candidate, candidates: [.init(address: entry, kind: "edk2")]))
        let offered = try await host.release(first, by: "agent")
        XCTAssertEqual(offered?.library?.added.map(\.name), ["CopyGuid"])

        let rows = await host.republish([other], by: "test")
        XCTAssertEqual(rows.map(\.outcome), ["published"], "\(rows)")
        let unpublished = await host.holdsUnpublishedWrites(other)
        XCTAssertFalse(unpublished, "the links are published with the C")
        let after = try await host.writer.latestRevision(module: other)?.rev
        XCTAssertEqual(after, (before ?? 0) + 1, "one revision")
        let manifest = try XCTUnwrap(try store.analysis(module: other))
        let code = try JSONSerialization.jsonObject(with: try store.object(manifest.artifact.sha256)) as? [String: Any]
        let row = (code?["functions"] as? [[String: Any]])?.first { ($0["entry"] as? String)?.lowercased() == theirs.lowercased() }
        XCTAssertNotNil(row?["registry"], "the function is a link now: \(String(describing: row))")
        let lease = await host.workLease(other)
        XCTAssertNil(lease, "given back")
    }
}
