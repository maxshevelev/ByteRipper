import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// TOOL_CONTRACTS M10: at most `maxOwners` owners run at once. The rule in
/// memory; the second test needs Ghidra and two modules, since an owner is a
/// Ghidra process.
final class GhidraHostOwnerRoomTests: XCTestCase {
    private func digest(_ byte: UInt8) -> SHA256Digest { SHA256Digest(data: Data([byte])) }

    func testTheIdlestUnheldOwnerMakesRoomAndAllHeldIsBusy() {
        let now = Date()
        let a = GhidraHost.RunningOwner(module: digest(1), lastUsed: now.addingTimeInterval(-600), held: true)
        let b = GhidraHost.RunningOwner(module: digest(2), lastUsed: now.addingTimeInterval(-300), held: false)
        let c = GhidraHost.RunningOwner(module: digest(3), lastUsed: now.addingTimeInterval(-60), held: false)
        XCTAssertEqual(GhidraHost.ownerRoom([a, b], max: 3), .room)
        XCTAssertEqual(GhidraHost.ownerRoom([a, b, c], max: 3), .close(digest(2)),
                       "the idlest one held by nobody, not the held one idle longer")
        XCTAssertEqual(GhidraHost.ownerRoom([a], max: 1), .busy)
    }

    func testAReadOfASecondModuleStopsTheFirstsOwnerWhenOneMayRun() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostOwnerRoom-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "GhidraHostOwnerRoomTests"), writer: store)
        await host.setMaxOwners(1)
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let one = SHA256Digest(data: first), two = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "One")
        _ = try await host.createCached(module: second, name: "Two")
        defer { Task { await host.stop(one); await host.stop(two) } }
        _ = try await host.read(one, "/v1/hello")
        _ = try await host.read(two, "/v1/hello")
        let oneRuns = await host.runningOwner(host.project(one)) != nil
        let twoRuns = await host.runningOwner(host.project(two)) != nil
        XCTAssertFalse(oneRuns, "the first owner made room")
        XCTAssertTrue(twoRuns)

        // One held in work: the other module's read is busy, and the held one runs on.
        try await host.take(two)
        do {
            _ = try await host.read(one, "/v1/hello")
            XCTFail("an owner held in work was stopped")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 503, "\(error)")
        }
        let stillRuns = await host.runningOwner(host.project(two)) != nil
        XCTAssertTrue(stillRuns)
    }
}
