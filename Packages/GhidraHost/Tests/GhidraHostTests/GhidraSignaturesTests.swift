import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A signature on a thunk of a registry entry (`Design/TOOL_CONTRACTS.md` §15):
/// the link is made by a publish, so this one needs a host and a store. What a
/// signature says, keeps and refuses is tried in memory (`Ia32Cases`), the
/// 8051's places in `GhidraHostIte8051Tests`.
final class GhidraSignaturesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraSignatures-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraSignaturesTests"),
                          writer: store)
        module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Module")
        try await host.take(module)
    }

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Calls

    private func read(_ path: String) async throws -> [String: Any] {
        let data = try await host.read(module, path)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @discardableResult
    private func post(_ path: String, _ object: [String: Any]) async throws -> [String: Any] {
        let data = try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: object))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private var entry = ""

    @discardableResult
    private func sign(_ signature: String, _ more: [String: Any] = [:]) async throws -> [String: Any] {
        try await post("/v1/set/signature",
                       ["address": entry, "signature": signature].merging(more) { $1 })
    }

    /// §2.3, F7: signing a thunk is a write on its target, also where the target
    /// is a link to a registry entry.
    func testSigningAThunkEditsItsLinkedTarget() async throws {
        let functions = try await post("/v1/export", [:])["functions"] as? [[String: Any]] ?? []
        let thunk = try XCTUnwrap(functions.first { $0["thunk"] as? Bool == true }?["entry"] as? String)
        entry = thunk
        let first = try await sign("UINT32 ThunkName(UINT32 One)")
        let target = try XCTUnwrap((first["thunk_of"] as? [String: Any])?["entry"] as? String, "\(first)")
        entry = target
        try await sign("UINT32 TargetName(UINT32 One)", ["reason": "the test's"])
        try await post("/v1/set/comment", ["address": target, "kind": "plate", "text": "The target of a thunk."])
        _ = try await host.library(module, .init(action: .candidate, candidates: [.init(address: target, kind: "edk2")]))
        _ = try await host.publish(module, by: "agent")
        func state() async throws -> String? {
            (try await read("/v1/function/\(target)")["library_entry"] as? [String: Any])?["state"] as? String
        }
        var now = try await state()
        XCTAssertEqual(now, "entry", "the target is a link now")
        entry = thunk
        try await sign("UINT32 ThunkName(UINT32 Renamed)")
        now = try await state()
        XCTAssertEqual(now, "edited")
    }
}
