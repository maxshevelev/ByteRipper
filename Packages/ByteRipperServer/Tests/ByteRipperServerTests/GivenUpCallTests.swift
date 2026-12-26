@testable import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// A call its client gave up runs to its end at the owner (`Design/TOOL_CONTRACTS.md`
/// §4, M15). Foundation's client on Linux can hang when a request is cancelled,
/// and no request of the process is answered after that. No Ghidra: `StandInOwner`.
final class GivenUpCallTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var owner: StandInOwner!
    private var module: SHA256Digest { owner.module }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GivenUpCallTests-\(UUID().uuidString)", isDirectory: true)
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        owner = try await StandInOwner("Module", projects: projects)
        host = GhidraHost(configuration: .init(projectsRoot: projects, ghidraHome: directory.appendingPathComponent("none"),
                                               holder: "local"),
                          writer: try ContentStore(root: directory.appendingPathComponent("store")))
        await host.setOwnerSilence(10)
        await host.setPublishPatience(20)
        try await host.take(module, holder: "one")
    }

    override func tearDown() async throws {
        owner.end()
        try? FileManager.default.removeItem(at: directory)
    }

    private func arrives(_ call: String, line: UInt = #line) async throws {
        for _ in 0..<500 where !owner.arrived.contains(call) { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(owner.arrived.contains(call), "\(call) never reached the owner", line: line)
    }

    /// The write has its answer, not a cancel, and the module goes on.
    func testAWriteGivenUpIsStillAnswered() async throws {
        let host = self.host!, module = self.module
        owner.holds = "rename/function"
        let write = Task { _ = try await host.write(module, "/v1/rename/function", body: Data("{}".utf8), holder: "one") }
        try await arrives("rename/function")
        write.cancel()
        // Long enough for a cancel to end it, were one to reach it.
        try await Task.sleep(nanoseconds: 300_000_000)
        owner.holds = nil
        let ended = await write.result
        XCTAssertNoThrow(try ended.get())
        XCTAssertEqual(owner.calls.filter { $0 == "rename/function" }.count, 1)

        _ = try await host.write(module, "/v1/rename/function", body: Data("{}".utf8), holder: "one")
        XCTAssertEqual(owner.calls.filter { $0 == "rename/function" }.count, 2)
        try await host.take(module, holder: "one")
        _ = try await host.releaseForClient(module, by: "one", holder: "one", discard: true)
        let held = await host.workLease(module)
        XCTAssertNil(held)
    }

    /// A transfer that has begun to write writes all it has.
    func testATransferGivenUpWritesToItsLast() async throws {
        let host = self.host!, module = self.module
        owner.holds = "rename/function"
        let carry = Task {
            try await host.carry((0..<4).map { .init(path: $0 < 3 ? "rename/function" : "set/data", body: ["n": $0], what: "x", place: "\($0)") },
                                 into: module, holder: "one").0
        }
        try await arrives("rename/function")
        carry.cancel()
        owner.holds = nil
        let written = try await carry.value
        XCTAssertEqual(written, 4)
        XCTAssertEqual(owner.calls.filter { ["rename/function", "set/data"].contains($0) }.count, 4)
    }

    /// A publish and a done that come while such a transfer still writes: the
    /// program is read after its last write, not between two.
    func testAPublishWaitsForTheWholeTransfer() async throws {
        let host = self.host!, module = self.module
        for done in [false, true] {
            let before = owner.calls.count
            owner.holds = "set/data"
            let carry = Task {
                try await host.carry([("rename/function", 0), ("set/data", 1), ("rename/function", 2), ("set/comment", 3)].map {
                    .init(path: $0.0, body: ["n": $0.1], what: "x", place: "\($0.1)") }, into: module, holder: "one")
            }
            for _ in 0..<500 where owner.arrived.last != "set/data" { try await Task.sleep(nanoseconds: 10_000_000) }
            carry.cancel()
            let publish = Task {
                if done { _ = try await host.releaseForClient(module, by: "one", holder: "one") }
                else { _ = try await host.publishForClient(module, by: "one", holder: "one") }
            }
            // Time enough for an export to begin, were it to begin now.
            try await Task.sleep(nanoseconds: 500_000_000)
            owner.holds = nil
            let carried = try await carry.value
            XCTAssertEqual(carried.0, 4, "\(carried.1)")
            // The stand-in exports nothing: the publish is refused at its export.
            _ = await publish.result
            let calls = Array(owner.calls[before...])
            let export = try XCTUnwrap(calls.firstIndex(of: "publish"), "\(calls)")
            XCTAssertEqual(calls[..<export].filter { ["rename/function", "set/data", "set/comments"].contains($0) }.count, 4,
                           "done: \(done), \(calls)")
        }
    }

    /// An owner that saves before it ends is given its time, and the project
    /// is put away though nobody waits for that any more.
    func testAPutAwayGivenUpLetsTheOwnerSave() async throws {
        let host = self.host!, module = self.module
        for forgets in [false, true] {
            if forgets {
                owner.end()
                owner = try await StandInOwner("Other", projects: directory.appendingPathComponent("projects"))
                try await host.take(self.module, holder: "one")
            }
            let module = forgets ? self.module : module
            owner.savesBeforeItEnds = true
            let call = Task {
                if forgets {
                    _ = try await host.forget(module, by: .init(holder: "one", name: "one", administers: true))
                } else {
                    _ = try await host.releaseForClient(module, by: "one", holder: "one", discard: true)
                }
            }
            try await arrives("stop")
            call.cancel()
            let ended = await call.result
            XCTAssertNoThrow(try ended.get(), "forgets: \(forgets)")
            for _ in 0..<200 where owner.savedInTime == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(owner.savedInTime, true, "forgets: \(forgets)")
            let held = await host.workLease(module), project = await host.project(module)
            XCTAssertNil(held)
            XCTAssertFalse(project.exists)
            // The discard's answer nobody heard is kept for the repeat (P16, rule 4).
            if !forgets { _ = try await host.releaseForClient(module, by: "one", holder: "one", discard: true) }
        }
    }

    /// Many at once, cancelled about when their answers come: the case that hung.
    /// On Linux alone: Foundation on the Mac is another and never did.
    func testManyGivenUpCallsLeaveTheOwnerAnswering() async throws {
        let host = self.host!, module = self.module
        // A thread, not a task: the hang leaves no thread to run one.
        let done = DispatchSemaphore(value: 0)
        Thread {
            if done.wait(timeout: .now() + 60) == .timedOut { fatalError("the calls given up hang the process") }
        }.start()
        defer { done.signal() }
        await withTaskGroup(of: Void.self) { group in
            let end = Date().addingTimeInterval(4)
            for _ in 0..<8 {
                group.addTask { while Date() < end {
                    let read = Task { _ = try await host.read(module, "/v1/unpublished", holder: "two") }
                    try? await Task.sleep(nanoseconds: UInt64.random(in: 0...4_000_000))
                    read.cancel()
                    _ = await read.result
                } }
            }
        }
        _ = try await host.read(module, "/v1/unpublished", holder: "two")
    }
}
