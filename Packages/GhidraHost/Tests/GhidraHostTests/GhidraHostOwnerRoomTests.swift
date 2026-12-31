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
        let text = GhidraHost.busyText(["PeiCore by agent-2", "BdsDxe by agent-1"], .number(2))
        XCTAssertTrue(text.contains("BdsDxe by agent-1; PeiCore by agent-2"), text)
        XCTAssertTrue(text.contains("not a defect to report"), text)
    }

    /// The reserve: short of memory the idlest unheld owner goes and all held
    /// is busy, though fewer run than may; with none running one is started.
    func testShortOfMemoryNoOwnerIsStartedBesideOthers() {
        let now = Date(), gib = 1 << 30
        let held = GhidraHost.RunningOwner(module: digest(1), lastUsed: now, held: true)
        let idle = GhidraHost.RunningOwner(module: digest(2), lastUsed: now, held: false)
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
        var held = await host.heldNow(module)
        XCTAssertTrue(held)
        await host.endCall(module)
        held = await host.heldNow(module)
        XCTAssertTrue(held, "one call still runs")
        await host.endCall(module)
        held = await host.heldNow(module)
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

    /// A lease that ended without a publish (expired, or a holder gone) leaves
    /// its writes in the project. Such an owner is never stopped to make room:
    /// the other module's read is busy, and the answer names who holds the
    /// owners and says to wait. Stopped on purpose, it saves first: the write
    /// is there when the module opens again.
    func testAnOwnerWithUnpublishedWritesIsNotStoppedAndAStopSavesThem() async throws {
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
        // The lease ends without a publish.
        try await host.dropLease(one, reason: "expired")
        await host.forgetHostLease(one)
        let holds = await host.holdsUnpublishedWrites(one)
        XCTAssertTrue(holds)

        do {
            _ = try await host.read(two, "/v1/hello")
            XCTFail("an owner holding unpublished writes was stopped to make room")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 503, "\(error)")
            XCTAssertTrue("\(error)".contains("One with unpublished writes"), "\(error)")
            XCTAssertTrue("\(error)".contains("repeat the same call"), "\(error)")
        }
        let oneRuns = await host.runningOwner(host.project(one)) != nil
        XCTAssertTrue(oneRuns)

        let stopped = await host.stop(one)
        XCTAssertTrue(stopped)
        let read = try await host.read(one, "/v1/function/\(entry)")
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: read) as? [String: Any])
        XCTAssertEqual(again["name"] as? String, "OwnerRoomKeptName", "the stop saved the write")
    }
}
