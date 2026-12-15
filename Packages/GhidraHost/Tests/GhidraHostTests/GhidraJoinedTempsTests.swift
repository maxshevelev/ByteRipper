import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// Issue 3da5af2b: two values listed apart that the decompiler joins into one
/// variable. The second name stopped the function from decompiling and was
/// answered as applied, and every later item of the batch failed. Needs the
/// module it was reported on, SHA-256 a36f264e…, in `GHIDRA_BDS_MODULE`.
final class GhidraJoinedTempsTests: XCTestCase {
    func testANameThatStopsTheDecompilerIsRefusedAndTheRestOfTheBatchGoesOn() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_BDS_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_BDS_MODULE is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraJoinedTemps-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraJoinedTempsTests"),
                              writer: try ContentStore(root: directory.appendingPathComponent("store")))
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "Bds", source: .init(document: "dump", node: "0.0.1"))
        defer { Task { await host.stop(module) } }
        try await host.take(module)

        func locals() async throws -> [[String: Any]] {
            let read = try JSONSerialization.jsonObject(with: try await host.read(module, "/v1/function/0x255D8"))
            return try XCTUnwrap((read as? [String: Any])?["locals"] as? [[String: Any]])
        }
        let temps = try await locals().filter { ($0["storage"] as? String)?.hasPrefix("HASH:") == true }
        XCTAssertGreaterThanOrEqual(temps.count, 3)
        let items = temps.enumerated().map { index, local in
            ["function": "0x255D8", "storage": local["storage"] ?? "", "first_use": local["first_use"] ?? "",
             "name": "Temp\(index)"]
        }
        let data = try await host.write(module, "/v1/rename/variables",
                                        body: JSONSerialization.data(withJSONObject: ["items": items]))
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(answer["items"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["ok"] as? Bool }, [true, false] + Array(repeating: true, count: temps.count - 2))
        XCTAssertTrue((rows[1]["error"] as? String ?? "").contains("does not decompile"), "\(rows[1])")
        let names = try await locals().compactMap { $0["name"] as? String }
        XCTAssertTrue(names.contains("Temp0"), "\(names)")
        XCTAssertFalse(names.contains("Temp1"), "\(names)")
        let stopped = await host.stop(module)
        XCTAssertTrue(stopped)
    }
}
