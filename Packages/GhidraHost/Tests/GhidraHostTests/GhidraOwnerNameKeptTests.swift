import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A review that names a place with the name the analysis gave it makes
/// that name its own: the review lists it, so a carry that wrote it finds it
/// there the next time instead of writing it again.
final class GhidraOwnerNameKeptTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    func testAnAnalysisNameGivenAgainIsTheReviews() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerNameKeptTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraOwnerNameKeptTests"),
                              writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "ItEc", source: .init(document: "dump", node: "0.0.3"))
        defer { Task { await host.stop(module) } }
        try await host.take(module)

        func held() async throws -> [String: Any] {
            let data = try await host.read(module, "/v1/held")
            return ((try JSONSerialization.jsonObject(with: data)) as? [String: Any])?["data"] as? [String: Any] ?? [:]
        }
        // The EC pass names the GPIO port D data register; it is the
        // analysis's name, not a review's.
        let answer = try JSONSerialization.jsonObject(with: try await host.write(
            module, "/v1/set/data", body: try JSONSerialization.data(withJSONObject: ["address": "0xF01604", "name": "GPIO_GPDRD"])))
            as? [String: Any] ?? [:]
        XCTAssertEqual(answer["name"] as? String, "GPIO_GPDRD", "\(answer)")
        let kept = try await held()
        XCTAssertEqual((kept["0xF01604"] as? [String: Any])?["name"] as? String, "GPIO_GPDRD", "\(kept.keys.sorted().prefix(20))")
    }
}
