import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The server's republish (`Design/TOOL_CONTRACTS.md` §8.5), with Ghidra: a
/// module the job leaves alone (P14), one whose export the store already has,
/// which makes no revision and is given back (P13, P15), and one the registry
/// gained a link for, published as an agent's publish would be. Every test
/// needs a Ghidra project: the job is the publish.
final class GhidraHostRepublishTests: XCTestCase {
    private var directory: URL?
    private var host: GhidraHost?
    private var module: SHA256Digest?

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// A refusal names the writer of a shared type with the start of its
    /// digest: "written by PeiCore" read as the module refusing itself when it
    /// was another board's PeiCore.
    func testATypeRefusalTellsTwoModulesOfOneNameApart() {
        let other = String(repeating: "95bbc806", count: 8)
        let said = GhidraHost.typeRefusal(["PEI_CORE_INSTANCE"], origins: ["PEI_CORE_INSTANCE": other],
                                          names: [other: "PeiCore"], version: 235, bits: "Ia32")
        XCTAssertTrue(said.contains("PEI_CORE_INSTANCE (written by PeiCore 95bbc806)"), said)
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

    /// Each EC revision is the person's to approve (2026-12-20): the job
    /// skips an EC module, published or not, and makes no revision of it.
    func testAnECModuleIsSkipped() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostRepublishEC-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostRepublishTests"), writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        self.host = host
        self.module = module
        _ = try await host.createCached(module: image, name: "ItEcNmD562", source: .init(document: "dump", node: "0.0.3"))
        try await host.take(module)
        _ = try await host.release(module, by: "agent")
        let before = try await store.latestRevision(module: module)?.rev
        let rows = await host.republish([module], by: "test")
        XCTAssertEqual(rows.map(\.outcome), ["skipped"], "\(rows)")
        XCTAssertEqual(rows.first?.reasons, ["an EC module: its revisions are approved one by one"])
        let after = try await store.latestRevision(module: module)?.rev
        XCTAssertEqual(after, before)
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
        _ = try await GhidraHost.$publisher.withValue(.agent(of: "maxim", token: "t")) {
            try await host.release(other, by: "agent")
        }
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

        // Asked for by somebody's request: the revision is the server's all the same (P17).
        let rows = await GhidraHost.$publisher.withValue(.agent(of: "ada", token: "t")) {
            await host.republish([other], by: "test")
        }
        XCTAssertEqual(rows.map(\.outcome), ["published"], "\(rows)")
        let publishers = try await host.writer.reviewHistory(module: other)?.revisions.map(\.publisher)
        XCTAssertEqual(publishers, [.agent(of: "maxim", token: "t"), .republish])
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
