import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A UEFI module (`GHIDRA_TYPE_MODULE`) made and published on the Ghidra the
/// server runs (`GHIDRA_PATCHED_HOME`), into a store of the test's own. The
/// recipe id names every patch of that Ghidra and a folder of the store, so a
/// new patch is tried here before it is deployed. A run without the image or
/// the install skips.
final class GhidraHostPatchedPublishTests: XCTestCase {
    func testAUefiModuleIsPublishedFromThePatchedGhidra() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["GHIDRA_TYPE_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_TYPE_MODULE names no UEFI image")
        }
        guard let home = environment["GHIDRA_PATCHED_HOME"], !home.isEmpty else {
            throw XCTSkip("GHIDRA_PATCHED_HOME is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostPatchedPublishTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let patched = URL(fileURLWithPath: home)
        let install = try GhidraInstall.find(home: patched)
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   ghidraHome: patched, idle: 300, holder: "GhidraHostPatchedPublishTests"),
                              writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "Patched", source: .init(document: "dump", node: "0.0.1"))
        defer { Task { await host.stop(module) } }
        try await host.take(module)

        let first = try await host.publish(module, by: "agent").manifest
        let id = first.recipe.id
        XCTAssertTrue(id.contains("-types"), id)
        XCTAssertTrue(id.contains("-lang-descriptor-tables-1-decomp-"), id)
        XCTAssertLessThanOrEqual(id.utf8.count, 255, id)
        XCTAssertNil(GhidraHost.languagePatchRefusal(language: "descriptor-tables-1",
                                                     decompiler: install.decompilerPatch, over: id))

        let answer = try await host.read(module, "/v1/functions")
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: answer) as? [String: Any])
        let functions = try XCTUnwrap(listed["functions"] as? [[String: Any]])
        let entry = try XCTUnwrap(functions.first?["entry"] as? String)
        _ = try await host.write(module, "/v1/rename/function", body: JSONSerialization.data(
            withJSONObject: ["address": entry, "name": "PatchedPublishName", "by": "agent"]))
        let second = try await host.publish(module, by: "agent").manifest
        XCTAssertEqual(second.recipe.id, id)
        XCTAssertEqual(second.reading?.rev, (first.reading?.rev ?? 0) + 1)
        XCTAssertTrue(try store.artifact(for: second).functions.contains { $0.name == "PatchedPublishName" })
        XCTAssertEqual(store.verify(), [])
        print("published \(id) (\(id.utf8.count) bytes)")
        let stopped = await host.stop(module)
        XCTAssertTrue(stopped)
    }
}
