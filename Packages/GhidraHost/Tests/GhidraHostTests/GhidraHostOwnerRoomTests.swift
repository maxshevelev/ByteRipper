import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// TOOL_CONTRACTS M10: at most `maxOwners` owners run at once. The rule in
/// memory; the second test needs Ghidra and two modules, since an owner is a
/// Ghidra process.
final class GhidraHostOwnerRoomTests: XCTestCase {
    private func digest(_ byte: UInt8) -> SHA256Digest { SHA256Digest(data: Data([byte])) }

    func testTheIdlestOwnerMakesRoomAndAllAtWorkIsBusy() {
        let now = Date()
        let a = GhidraHost.RunningOwner(module: digest(1), lastUsed: now.addingTimeInterval(-600), atWork: true)
        let b = GhidraHost.RunningOwner(module: digest(2), lastUsed: now.addingTimeInterval(-300), atWork: false)
        let c = GhidraHost.RunningOwner(module: digest(3), lastUsed: now.addingTimeInterval(-60), atWork: false)
        XCTAssertEqual(GhidraHost.ownerRoom([a, b], max: 3), .room)
        XCTAssertEqual(GhidraHost.ownerRoom([a, b, c], max: 3), .close(digest(2)),
                       "the idlest one, not the one at work that was used before it")
        XCTAssertEqual(GhidraHost.ownerRoom([a], max: 1), .busy)
        XCTAssertEqual(GhidraHost.ownerRoom([a, a], max: 2, extra: 1), .room, "the one above the most takes no place")
        let text = GhidraHost.busyText(["PeiCore by agent-2", "BdsDxe by agent-1"], .number(2))
        XCTAssertTrue(text.contains("BdsDxe by agent-1; PeiCore by agent-2"), text)
        XCTAssertTrue(text.contains("not a defect to report"), text)
    }

    /// The reserve: short of memory the idlest unheld owner goes and all held
    /// is busy, though fewer run than may; with none running one is started.
    func testShortOfMemoryNoOwnerIsStartedBesideOthers() {
        let now = Date(), gib = 1 << 30
        let held = GhidraHost.RunningOwner(module: digest(1), lastUsed: now, atWork: true)
        let idle = GhidraHost.RunningOwner(module: digest(2), lastUsed: now, atWork: false)
        XCTAssertEqual(GhidraHost.ownerRoom([held, idle], max: 4, memoryShort: true), .close(digest(2)))
        XCTAssertEqual(GhidraHost.ownerRoom([held], max: 4, memoryShort: true), .busy)
        XCTAssertEqual(GhidraHost.ownerRoom([], max: 4, memoryShort: true), .room)
        func short(_ available: Int?, reserve: Int, starting: Int = 0) -> Bool {
            GhidraHost.memoryShort(available: available.map { UInt64($0) }, reserve: reserve, starting: starting)
        }
        XCTAssertTrue(short(2 * gib, reserve: gib), "the one to be started counts")
        XCTAssertFalse(short(2 * gib + 1, reserve: gib))
        XCTAssertTrue(short(3 * gib, reserve: gib, starting: 1), "and so does one that is starting")
        XCTAssertFalse(short(0, reserve: 0), "no reserve asks nothing")
        XCTAssertFalse(short(nil, reserve: gib), "the system tells nothing")
        let text = GhidraHost.busyText(["PeiCore by agent-2"], .memory)
        XCTAssertTrue(text.contains("too little memory") && text.contains("PeiCore by agent-2"), text)
    }

    /// Any call that goes through a module's owner — a sibling transfer's
    /// source, a preview by a non-holder — holds it until the call ends.
    func testACallInFlightHoldsItsOwner() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostOwnerRoomCalls-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects")),
                              writer: store)
        let module = digest(7)
        await host.beginCall(module)
        await host.beginCall(module)
        var held = await host.atWork(module)
        XCTAssertTrue(held)
        await host.endCall(module)
        held = await host.atWork(module)
        XCTAssertTrue(held, "one call still runs")
        await host.endCall(module)
        held = await host.atWork(module)
        XCTAssertFalse(held)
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
        // Two first calls for one module at once start one owner, not two
        // that fight over Ghidra's project lock.
        async let first1 = host.read(one, "/v1/hello")
        async let first2 = host.read(one, "/v1/hello")
        _ = try await (first1, first2)
        _ = try await host.read(two, "/v1/hello")
        let oneRuns = await host.runningOwner(host.project(one)) != nil
        let twoRuns = await host.runningOwner(host.project(two)) != nil
        XCTAssertFalse(oneRuns, "the first owner made room")
        XCTAssertTrue(twoRuns)

        // In work, and idle: it gives up its place all the same, and stays in work.
        try await host.take(two)
        _ = try await host.read(one, "/v1/hello")
        let twoStill = await host.runningOwner(host.project(two)) != nil
        XCTAssertFalse(twoStill)
        let lease = await host.workLease(two)
        XCTAssertNotNil(lease)
    }

    /// Unpublished writes hold no place: the owner saves them before it ends, and
    /// they are there, counted as before, when the module's next call starts it.
    func testAnOwnerWithUnpublishedWritesGivesUpItsPlaceAndKeepsThem() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostOwnerRoomWrites-\(UUID().uuidString)", isDirectory: true)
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

        _ = try await host.take(one)
        let functions = try await host.read(one, "/v1/functions")
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: functions) as? [String: Any])
        let entry = try XCTUnwrap((listed["functions"] as? [[String: Any]])?.first?["entry"] as? String)
        _ = try await host.write(one, "/v1/rename/function", body: JSONSerialization.data(
            withJSONObject: ["address": entry, "name": "OwnerRoomKeptName", "by": "agent"]))
        let before = await host.unpublishedWrites(one)
        XCTAssertGreaterThan(before ?? 0, 0)
        _ = try await host.read(two, "/v1/hello")
        let oneRuns = await host.runningOwner(host.project(one)) != nil
        XCTAssertFalse(oneRuns)
        let stopped = await host.unpublishedWrites(one)
        XCTAssertEqual(stopped, before)

        let read = try await host.read(one, "/v1/function/\(entry)")
        let after = await host.unpublishedWrites(one)
        XCTAssertEqual(after, before)
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: read) as? [String: Any])
        XCTAssertEqual(again["name"] as? String, "OwnerRoomKeptName", "saved before its owner ended")
    }
}
