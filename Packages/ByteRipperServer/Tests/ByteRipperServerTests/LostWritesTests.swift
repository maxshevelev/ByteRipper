import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// Nothing is built on a loss unseen (`Design/TOOL_CONTRACTS.md` §2.2, W2 and
/// W3): the host's side, from the files an owner leaves. The owner's side is
/// `RecordCases.java`. No Ghidra: `StandInOwner`.
final class LostWritesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var owner: StandInOwner!
    private var store: ContentStore!
    private var module: SHA256Digest { owner.module }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LostWritesTests-\(UUID().uuidString)", isDirectory: true)
        owner = try await StandInOwner("Module", projects: directory.appendingPathComponent("projects", isDirectory: true))
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        try await startHost()
        try await host.take(module, holder: "one")
    }

    private func startHost() async throws {
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects", isDirectory: true),
                                               ghidraHome: directory.appendingPathComponent("none"), holder: "local",
                                               leasesFile: directory.appendingPathComponent("leases.json")),
                          writer: store)
        await host.setOwnerSilence(1)
        await host.setPublishPatience(20)
    }

    override func tearDown() async throws {
        owner.end()
        try? FileManager.default.removeItem(at: directory)
    }

    /// As `WriteRecord` puts a loss down.
    private func lose(_ ids: String...) throws {
        let losses = ids.map {
            #"{"id":"\#($0)","at":"2026-12-24T10:00:00Z","count":2,"writes":[{"number":7,"kind":"rename_function","#
                + #""holder":"one","places":["0x400"]},{"number":8,"kind":"type","places":["module"],"types":["PORT"],"outside":true}]}"#
        }
        try Data(#"{"losses":[\#(losses.joined(separator: ","))]}"#.utf8)
            .write(to: owner.folder.appendingPathComponent("writes-losses"))
    }

    private func refusal(_ body: () async throws -> Void, line: UInt = #line) async -> GhidraHostError? {
        do {
            try await body()
            XCTFail("not refused", line: line)
        } catch let error as GhidraHostError { return error } catch { XCTFail("\(error)", line: line) }
        return nil
    }

    private func write(_ holder: String = "one") async throws {
        _ = try await host.write(module, "/v1/rename/function", body: Data("{}".utf8), holder: holder)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEveryWayToBuildOnALossIsRefusedAndAReadIsMarked() async throws {
        try lose("a")
        let module = self.module
        for (name, call) in [
            ("write", { try await self.write() }),
            ("publish", { _ = try await self.host.publishForClient(module, by: "x", holder: "one") }),
            ("dry run", { _ = try await self.host.previewForClient(module, holder: "one") }),
            ("done", { _ = try await self.host.releaseForClient(module, by: "x", holder: "one") }),
        ] as [(String, () async throws -> Void)] {
            let said = await refusal(call)
            XCTAssertEqual(said?.code, "writes_lost", name)
            XCTAssertEqual(said?.status, 409, name)
            XCTAssertTrue(said?.message.contains("0x400 (rename_function)") == true, said?.message ?? name)
        }
        XCTAssertFalse(owner.calls.contains("rename/function"), "\(owner.calls)")
        let read = try object(try await host.read(module, "/v1/hello", holder: "one"))
        XCTAssertEqual((read["writes_lost"] as? [String: Any])?["count"] as? Int, 2)
        // Another's dry run reads: it is not the one whose work was lost.
        let other = await refusal { _ = try await self.host.previewForClient(module, holder: "two") }
        XCTAssertNotEqual(other?.code, "writes_lost")
    }

    func testATakeTellsItUntilAWriteIsDone() async throws {
        try lose("a", "b")
        for _ in 0..<2 {
            let taken = try object(try await host.takeForClient(module, holder: "one"))
            let lost = try XCTUnwrap(taken["writes_lost"] as? [String: Any])
            XCTAssertEqual(lost["count"] as? Int, 4, "one take answers both")
            let first = try XCTUnwrap((lost["losses"] as? [[String: Any]])?.first?["writes"] as? [[String: Any]])
            XCTAssertEqual(first.map { $0["outside"] as? Bool }, [nil, true])
        }
        // The server restarted in between: told stays told.
        try await startHost()
        try await write()
        let after = try object(try await host.takeForClient(module, holder: "one"))
        XCTAssertNil(after["writes_lost"])
        let listed = try object(try await host.read(module, "/v1/unpublished", holder: "one"))
        XCTAssertEqual((listed["writes_lost"] as? [String: Any])?["count"] as? Int, 4, "shown until the next revision")
        let marked = try object(try await host.read(module, "/v1/hello", holder: "one"))
        XCTAssertNil(marked["writes_lost"])
        // A later loss is a new one.
        try lose("a", "b", "c")
        let again = await refusal { try await self.write() }
        XCTAssertEqual(again?.code, "writes_lost")
    }

    func testALossIsShownUntilTheNextRevision() async throws {
        try lose("a")
        _ = try await host.takeForClient(module, holder: "one")
        var row = await host.summaries().first
        XCTAssertNotNil(row?.writesLost)
        let project = await host.project(module)
        var state = try project.state()
        state.published = .init(artifact: "00", recipe: "r", review: nil, description: nil, rev: 1, at: "t", writes: 1)
        try project.write(state)
        row = await host.summaries().first
        XCTAssertNil(row?.writesLost)
    }

    func testARefusedWriteAndADryRunDoNotEndIt() async throws {
        try lose("a")
        _ = try await host.takeForClient(module, holder: "one")
        _ = await refusal { try await self.write("two") }
        _ = await refusal { _ = try await self.host.previewForClient(self.module, holder: "one") }
        let taken = try object(try await host.takeForClient(module, holder: "one"))
        XCTAssertNotNil(taken["writes_lost"])
    }

    /// The work given up knowingly takes the loss with it, and the next holder sees none.
    func testADiscardIsNotRefused() async throws {
        try lose("a")
        _ = try await host.releaseForClient(module, by: "x", holder: "one", discard: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.folder.path))
    }

    func testAForgetAndACloseAreNotRefused() async throws {
        try lose("a")
        _ = try await host.closeLease(module, by: "admin")
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.folder.path))
        let other = try await StandInOwner("Other", projects: directory.appendingPathComponent("projects", isDirectory: true))
        defer { other.end() }
        try FileManager.default.createDirectory(at: other.folder, withIntermediateDirectories: true)
        try Data(#"{"losses":[{"id":"z","at":"t","count":1,"writes":[]}]}"#.utf8)
            .write(to: other.folder.appendingPathComponent("writes-losses"))
        _ = try await host.forget(other.module, by: .init(holder: "one", name: "one", administers: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.folder.path))
    }

    /// No owner lives and the record is ahead: the writes count as unpublished,
    /// and the server's jobs pass the module over.
    func testAnUnsettledRecordIsNoPublishedModule() async throws {
        try Data("5".utf8).write(to: owner.folder.appendingPathComponent("writes"))
        let project = await host.project(module)
        var state = try project.state()
        state.published = .init(artifact: "00", recipe: "r", review: nil, description: nil, rev: 1, at: "t", writes: 5)
        try project.write(state)
        owner.process.terminate()
        while owner.process.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        var holds = await host.holdsUnpublishedWrites(module)
        XCTAssertFalse(holds)
        try Data(#"{"run":"r","number":6,"writes":[{"number":6,"kind":"type","places":["module"]}]}"#.utf8)
            .write(to: owner.folder.appendingPathComponent("write-record"))
        holds = await host.holdsUnpublishedWrites(module)
        XCTAssertTrue(holds)
        let left = await host.unpublishedWrites(module)
        XCTAssertEqual(left, 1)
        let passed = await host.mayHaveLost(module)
        XCTAssertTrue(passed)
    }

    /// A loss drops a kept refusal; a stored revision's answer stays.
    func testAKeptAnswerFromBeforeALoss() async throws {
        let module = self.module, now = Date()
        func keep(stored: Bool) async {
            await host.setKept(.init(call: .publish(by: "x", reasons: [:]), result: .success(Data(#"{"revision":3}"#.utf8)),
                                     planned: now, ended: now, isStored: stored), module: module, holder: "one")
        }
        try lose("a")
        await keep(stored: true)
        let given = try object(try await host.publishForClient(module, by: "x", holder: "one"))
        XCTAssertNotNil(given["kept"])
        await keep(stored: false)
        let refused = await refusal { _ = try await self.host.publishForClient(module, by: "x", holder: "one") }
        XCTAssertEqual(refused?.code, "writes_lost")
    }

    /// The last owner died and nobody has started one since: the first call that
    /// asks starts it, hears of the loss and is refused, whichever way it writes.
    func testALossNobodyHasPutDownYetStopsEveryKindOfWrite() async throws {
        let module = self.module, owner = self.owner!
        await host.setStartsOwner { _ in try owner.startAgain() }
        let before = try Data(contentsOf: owner.folder.appendingPathComponent("state.json"))
        func body(_ said: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: said) }
        let source = SHA256Digest(data: Data("source".utf8)).hex
        for (run, call) in [
            ("rename", { try await self.write() }),
            ("withdraw", { _ = try await self.host.write(module, "/v1/type", body: try body(["name": "PORT", "delete": true, "shared": true]),
                                                         holder: "one") }),
            ("transfer", { _ = try await self.host.write(module, GhidraHost.siblingTransferPath, body: try body(["source": source]),
                                                         holder: "one") }),
            ("library", { _ = try await self.host.library(module, .init(action: .apply, address: "0x400", reason: "x"),
                                                          holder: "one") }),
        ] as [(String, () async throws -> Void)] {
            try await owner.kill()
            try Data(#"{"run":"\#(run)","number":6,"writes":[{"number":6,"kind":"type","holder":"one","places":["module"]}]}"#.utf8)
                .write(to: owner.folder.appendingPathComponent("write-record"))
            let said = await refusal(call)
            XCTAssertEqual(said?.code, "writes_lost", "\(run): \(said?.message ?? "")")
        }
        XCTAssertFalse(owner.calls.contains { ["type", "rename/function", "library/apply"].contains($0) }, "\(owner.calls)")
        XCTAssertEqual(try Data(contentsOf: owner.folder.appendingPathComponent("state.json")), before)
    }

    func testAWriteThatWroteNothingDoesNotEndIt() async throws {
        try lose("a")
        _ = try await host.takeForClient(module, holder: "one")
        owner.counts = false
        try await write()
        let taken = try object(try await host.takeForClient(module, holder: "one"))
        XCTAssertNotNil(taken["writes_lost"])
    }

    func testARecordThatCannotBeReadEndsTheCall() async throws {
        try Data("{".utf8).write(to: owner.folder.appendingPathComponent("writes-losses"))
        let refused = await refusal { try await self.write() }
        XCTAssertEqual(refused?.status, 500)
        XCTAssertFalse(owner.calls.contains("rename/function"))
    }

    /// The packed files are the module's: neither the places since the last save nor a loss.
    func testTheRecordAndALossAreNotPacked() async throws {
        try lose("a")
        for name in ["write-record", "writes-told", "writes", "writes-journal"] {
            try Data("{}".utf8).write(to: owner.folder.appendingPathComponent(name))
        }
        let staged = try ProjectPack.stage(await host.project(module), scratch: directory)
        let names = try FileManager.default.contentsOfDirectory(atPath: staged.path).filter { $0.hasPrefix("writ") }.sorted()
        XCTAssertEqual(names, ["writes", "writes-journal"])
    }
}
