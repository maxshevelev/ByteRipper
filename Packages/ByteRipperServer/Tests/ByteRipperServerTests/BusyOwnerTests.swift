import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// An owner answers one call at a time, so while it exports it is silent
/// (`Design/TOOL_CONTRACTS.md` §8.6, P16): it lives all the same, and what it
/// holds is not known until it answers. No Ghidra: `StandInOwner`.
final class BusyOwnerTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var owner: StandInOwner!
    private var module: SHA256Digest { owner.module }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BusyOwnerTests-\(UUID().uuidString)", isDirectory: true)
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        owner = try await StandInOwner("Module", projects: projects)
        host = GhidraHost(configuration: .init(projectsRoot: projects, ghidraHome: directory.appendingPathComponent("none"),
                                               holder: "local"),
                          writer: try ContentStore(root: directory.appendingPathComponent("store")))
        // Whole seconds: Foundation on Linux takes less for no limit at all.
        await host.setOwnerSilence(1)
        await host.setPublishPatience(0.5)
        try await host.take(module, holder: "one")
    }

    override func tearDown() async throws {
        owner.end()
        try? FileManager.default.removeItem(at: directory)
    }

    private func refusal(_ body: () async throws -> Void, line: UInt = #line) async -> GhidraHostError? {
        do {
            try await body()
            XCTFail("not refused", line: line)
        } catch let error as GhidraHostError { return error } catch { XCTFail("\(error)", line: line) }
        return nil
    }

    private func dryRunStarts(by holder: String) async {
        let running = await refusal { _ = try await self.host.previewForClient(self.module, holder: holder) }
        XCTAssertEqual(running?.code, "publish_running")
    }

    /// The time a call is given is kept on Linux too, where Foundation waited a
    /// minute for each.
    func testASilentOwnerIsWaitedForAsLongAsTold() async throws {
        owner.busy = true
        let asked = Date()
        let answering = await host.runningOwner(host.project(module))
        XCTAssertNil(answering)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 10)
    }

    func testACloseEndsAnOwnerThatExportsBeforeItsFolderGoes() async throws {
        owner.busy = true
        await dryRunStarts(by: "two")
        XCTAssertTrue(owner.process.isRunning)
        _ = try await host.closeLease(module, by: "admin")
        XCTAssertFalse(owner.process.isRunning, "a living owner in a folder that is gone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.folder.path))
        let left = await host.dryRuns.count
        XCTAssertEqual(left, 0, "what it exported for has ended")
        let held = await host.workLease(module)
        XCTAssertNil(held)
    }

    /// The count waited for comes from the folder once the owner has ended: the
    /// done may not give back what the close is putting away.
    func testADoneThatWaitsForItsCountIsClosedWithTheLease() async throws {
        try Data("0".utf8).write(to: owner.folder.appendingPathComponent("writes"))
        await host.setPublishPatience(20)
        owner.busy = true
        let done = Task { await self.refusal { _ = try await self.host.releaseForClient(self.module, by: "agent", holder: "one") } }
        try await Task.sleep(nanoseconds: 300_000_000)
        let closed = try await host.closeLease(module, by: "admin")
        XCTAssertEqual(closed.holder, "one")
        let told = await done.value
        XCTAssertTrue(told?.message.contains("closed by admin") == true, told?.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.folder.path))
    }

    /// A module made anew after a forget must not be packed as the project of
    /// a revision the forgotten one published.
    func testAForgetDropsTheModulesOpenPublishesAndNoOthers() async throws {
        let store = await host.store
        let object = SHA256Digest(data: Data("object".utf8)), other = SHA256Digest(data: Data("other".utf8))
        for (id, module) in [("1-forgotten", self.module), ("2-other", other)] {
            var journal = PublishJournal(
                id: id, module: module, by: "agent", startedAt: "2026-12-13T05:41:06Z", planned: 1, reviewed: true,
                takeTypeConflicts: false, take: .none, offered: [], exported: object, document: object, description: object,
                identity: ModuleIdentity(sha256: module, size: 1, name: id, kind: "PE32", language: "x86",
                                         imageBase: "0x0", phase: "dxe", ec: nil),
                recipe: AnalysisRecipe(id: "code-v14", exporter: 14, ghidra: "12.2", script: "ExportCode.java"),
                source: SourceIdentity(path: nil, document: nil, node: nil), replace: false, typeConflicts: [],
                typeConflictsTaken: [], typeConflictOrigins: [:])
            journal.files = []
            try store.putJournal(id: id, data: try JSONEncoder().encode(journal))
        }
        try await host.recoverPublishes()
        _ = try await host.forget(module, by: .init(holder: "one", name: "one", administers: true))
        XCTAssertEqual(try store.journals().map(\.id), ["2-other"])
        let unfinished = await host.unfinished
        XCTAssertEqual(Array(unfinished.keys), [other])
    }

    func testAnothersDryRunEndedByACloseIsToldToRepeat() async throws {
        owner.busy = true
        await host.setPublishPatience(30)
        let dryRun = Task { await self.refusal { _ = try await self.host.previewForClient(self.module, holder: "two") } }
        try await Task.sleep(nanoseconds: 300_000_000)
        _ = try await host.closeLease(module, by: "admin")
        let told = await dryRun.value
        XCTAssertEqual(told?.status, 503)
        XCTAssertTrue(told?.message.contains("put away") == true, told?.message ?? "")
        XCTAssertFalse(told?.message.contains("your lease") == true)
    }

    /// Nothing is changed, nobody is told of a closed lease, and the work goes on.
    func testAnOwnerThatDoesNotEndKeepsItsFolderAndTheLease() async throws {
        await host.setSignalOwner { _, _, _ in false }
        owner.busy = true
        let running = await refusal { _ = try await self.host.publishForClient(self.module, by: "agent", holder: "one") }
        XCTAssertEqual(running?.code, "publish_running")
        let close = await refusal { _ = try await self.host.closeLease(self.module, by: "admin") }
        XCTAssertEqual(close?.status, 503)
        owner.busy = false
        await host.setPublishPatience(20)
        let ended = await refusal { _ = try await self.host.publishForClient(self.module, by: "agent", holder: "one") }
        XCTAssertTrue(ended?.message.contains("exports nothing") == true, ended?.message ?? "")

        owner.busy = true
        let discard = await refusal { _ = try await self.host.release(self.module, by: nil, holder: "one", discard: true) }
        XCTAssertEqual(discard?.status, 503)
        let forget = await refusal { _ = try await self.host.forget(self.module, by: .init(holder: "one", name: "one", administers: true)) }
        XCTAssertEqual(forget?.status, 503)
        let held = await host.workLease(module)
        XCTAssertEqual(held?.holder, "one")
        XCTAssertTrue(owner.process.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: owner.folder.path))
        let marked = await host.puttingAway.count
        XCTAssertEqual(marked, 0)
    }

    /// The server and every owner run as one user: a wrong pid would end
    /// another module's review, or the server.
    func testOnlyAProcessKnownToBeTheOwnerIsSignalled() async throws {
        let other = try await StandInOwner("Other", projects: directory.appendingPathComponent("projects"))
        defer { other.end() }
        let project = await host.project(module)
        let wrong = OwnerRecord(pid: other.process.pid, port: 1, startedAt: "t")
        XCTAssertFalse(GhidraHost.signal(SIGTERM, wrong, of: project))
        XCTAssertFalse(GhidraHost.signal(SIGTERM, OwnerRecord(pid: 1, port: 1, startedAt: "t"), of: project))
        XCTAssertFalse(GhidraHost.isOwner(nil, of: module), "a command line that cannot be read")
        try JSONEncoder().encode(wrong).write(to: owner.folder.appendingPathComponent("owner.json"))
        _ = try await host.closeLease(module, by: "admin")
        XCTAssertTrue(other.process.isRunning)
    }

    func testADiscardWhoseClientHungUpIsAnsweredToTheRepeat() async throws {
        try await GhidraHost.$callerGone.withValue({ true }) {
            _ = try await self.host.releaseForClient(self.module, by: "agent", holder: "one", discard: true)
        }
        let kept = try await host.releaseForClient(module, by: "agent", holder: "one", discard: true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        XCTAssertNotNil(object["kept"])
        let after = await refusal { _ = try await self.host.releaseForClient(self.module, by: "agent", holder: "one", discard: true) }
        XCTAssertEqual(after?.status, 409)
    }

    func testAnECReapplyWritesUnderItsOwnLeaseOnly() async throws {
        let ec = try await StandInOwner("EC", projects: directory.appendingPathComponent("projects"), kind: """
        "kind": "EC", "ec": {"family": "ite-8051", "extent": 6, "extent_source": "test", "slice_size": 6,
                             "raw_sha256": "00", "masked": [], "chip_read": false}
        """)
        defer { ec.end() }
        await host.setOwnerSilence(10)
        try await host.take(ec.module, holder: "one")
        ec.busy = true
        let call = Task { await self.refusal { _ = try await self.host.write(ec.module, "/v1/ec/reapply", body: Data("{}".utf8), holder: "one") } }
        try await Task.sleep(nanoseconds: 300_000_000)
        await host.endLease(ec.module)
        try await host.take(ec.module, holder: "two")
        ec.busy = false
        let refused = await call.value
        XCTAssertEqual(refused?.status, 409)
        XCTAssertTrue(refused?.message.contains("in work by two") == true, refused?.message ?? "")
        // The boards the catalogue knows are told to every owner (§16.1 L7): no write of the program.
        XCTAssertEqual(ec.calls.filter { $0 != "boards" }, [])
    }

    func testAForgetEndsAnOwnerThatExports() async throws {
        owner.busy = true
        await dryRunStarts(by: "two")
        _ = try await host.forget(module, by: .init(holder: "one", name: "one", administers: true))
        XCTAssertFalse(owner.process.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.folder.path))
    }

    func testAPublishWaitsForAnothersDryRunAndSaysSoToAReader() async throws {
        owner.busy = true
        let first = await refusal { _ = try await self.host.publishForClient(self.module, by: "agent", holder: "one") }
        XCTAssertEqual(first?.code, "publish_running", first?.message ?? "")
        let read = try await host.read(module, "/v1/unpublished", holder: "two")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: read) as? [String: Any])
        XCTAssertEqual((object["publish"] as? [String: Any])?["state"] as? String, "running")
        XCTAssertNotNil(object["note"])
        let own = await refusal { _ = try await self.host.owner(of: self.module) }
        XCTAssertEqual(own?.status, 503, "what is no client's work does not wait")

        owner.busy = false
        await host.setPublishPatience(20)
        let ended = await refusal { _ = try await self.host.publishForClient(self.module, by: "agent", holder: "one") }
        XCTAssertTrue(ended?.message.contains("exports nothing") == true, "it came as far as its export: \(ended?.message ?? "")")
    }

    /// The count a living owner has not told is not the one of its last save.
    func testWritesAreNotCountedFromTheFolderWhileTheOwnerLives() async throws {
        try Data("0".utf8).write(to: owner.folder.appendingPathComponent("writes"))
        owner.writes = 3
        owner.busy = true
        let unknown = await host.unpublishedWrites(module, patience: 0.1)
        XCTAssertNil(unknown)
        let asked = Task { await self.host.unpublishedWrites(self.module, patience: 20) }
        try await Task.sleep(nanoseconds: 300_000_000)
        owner.busy = false
        let counted = await asked.value
        XCTAssertEqual(counted, 3)
        owner.process.terminate()
        while owner.process.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        let saved = await host.unpublishedWrites(module)
        XCTAssertEqual(saved, 0, "with none living, the count it left")
    }

    /// A library call's plan takes a while: its write goes in under the lease
    /// it was allowed by, or not at all.
    func testAPlannedWriteGoesInUnderItsOwnLeaseOnly() async throws {
        let module = self.module
        let lease = await host.workLease(module)
        let allowed = try XCTUnwrap(lease)
        func write() async throws {
            _ = try await host.write(module, "/v1/library/apply", body: Data("{}".utf8), byHost: true, allowedBy: allowed)
        }
        try await write()
        let before = owner.calls.filter { $0 == "library/apply" }.count
        XCTAssertEqual(before, 1)
        await host.endLease(module)
        let nobodys = await refusal { try await write() }
        XCTAssertEqual(nobodys?.status, 409)
        try await host.take(module, holder: "two")
        let anothers = await refusal { try await write() }
        XCTAssertEqual(anothers?.status, 409)
        XCTAssertEqual(owner.calls.filter { $0 == "library/apply" }.count, before)
    }

    func testAProjectIsPutAwayOnceAndOthersAreToldBusy() async throws {
        await host.putsAway(module)
        for (name, call) in [
            ("discard", { _ = try await self.host.release(self.module, by: nil, holder: "one", discard: true) }),
            ("forget", { _ = try await self.host.forget(self.module, by: .init(holder: "one", name: "one", administers: true)) }),
            ("close", { _ = try await self.host.closeLease(self.module, by: "other") }),
            ("read", { _ = try await self.host.read(self.module, "/v1/functions", holder: "two") })
        ] as [(String, () async throws -> Void)] {
            let refused = await refusal(call)
            XCTAssertEqual(refused?.status, 503, name)
            XCTAssertFalse(refused?.message.contains("your lease") == true, name)
        }
        XCTAssertTrue(owner.process.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: owner.folder.path))
    }
}

private extension GhidraHost {
    func endLease(_ module: SHA256Digest) { leaseBook.leases[module.hex] = nil }

    func putsAway(_ module: SHA256Digest) {
        puttingAway[module] = .closed(LeaseEnd(holder: "one", since: "s", closedBy: "admin", at: "t", told: false))
    }
}
