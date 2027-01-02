@testable import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// The places of the Ghidra processes and the line for them
/// (`Design/TOOL_CONTRACTS.md` M10, §10 "Room for an owner"). No Ghidra:
/// `StandInOwner`, which the host starts and ends as it does a real one.
final class OwnerLineTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var owners: [StandInOwner] = []
    private let started = Started()

    /// `count` modules, none running.
    private func modules(_ count: Int, places: Int, patience: TimeInterval = 20,
                         kind: String = #""kind": "PE""#) async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwnerLineTests-\(UUID().uuidString)", isDirectory: true)
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        for index in 0..<count {
            let owner = try await StandInOwner("Module\(index)", projects: projects, kind: kind)
            owner.endsAtOnce = true
            try await owner.kill()
            owners.append(owner)
        }
        host = GhidraHost(configuration: .init(projectsRoot: projects, ghidraHome: directory.appendingPathComponent("none"),
                                               holder: "local"),
                          writer: try ContentStore(root: directory.appendingPathComponent("store")))
        let all = Dictionary(uniqueKeysWithValues: owners.map { ($0.module, $0) }), started = self.started
        await host.setStartsOwner { project in
            started.add(project.module)
            return try all[project.module]!.startAgain()
        }
        await host.setMaxOwners(places)
        await host.setOwnerSilence(1)
        await host.setPlacePatience(patience)
    }

    override func tearDown() async throws {
        owners.forEach { $0.end() }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func read(_ index: Int, _ call: String = "data") -> Task<Void, Error> {
        let host = self.host!, module = owners[index].module
        return Task { _ = try await host.preview(module, "/v1/\(call)", body: Data("{}".utf8)) }
    }

    /// A call that keeps the module at work until `holds` is nil again.
    private func work(_ index: Int) async throws -> Task<Void, Error> {
        owners[index].holds = "long"
        let call = read(index, "long")
        try await until { self.owners[index].arrived.contains("long") }
        return call
    }

    private func until(_ what: String = "it did not come", line: UInt = #line, _ holds: () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await holds() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail(what, line: line)
    }

    private func refusal(_ call: Task<Void, Error>, line: UInt = #line) async -> GhidraHostError? {
        do { try await call.value } catch { return error as? GhidraHostError }
        XCTFail("it was answered", line: line)
        return nil
    }

    /// In work and with unpublished writes, but idle: it gives up its place,
    /// and stays in work.
    func testAnIdleModuleInWorkGivesUpItsPlace() async throws {
        try await modules(2, places: 1)
        try await host.take(owners[0].module, holder: "one")
        owners[0].writes = 5
        try await read(0).value
        try await read(1).value
        XCTAssertFalse(owners[0].runs)
        let lease = await host.workLease(owners[0].module)
        XCTAssertEqual(lease?.holder, "one")
        try await read(0).value
        XCTAssertEqual(started.all, [0, 1, 0].map { owners[$0].module })
    }

    /// M10: a walk over other modules takes the places of the walk, not that of
    /// the module in work, though this one is idle longest.
    func testAWalkLeavesTheModuleInWorkItsPlace() async throws {
        try await modules(5, places: 2)
        try await host.take(owners[0].module, holder: "one")
        try await read(0).value
        for index in 1...4 { try await read(index).value }
        XCTAssertTrue(owners[0].runs)
        XCTAssertEqual(owners.map(\.runs), [true, false, false, false, true])
        try await read(0).value
        XCTAssertEqual(started.all, [0, 1, 2, 3, 4].map { owners[$0].module })
    }

    /// M10: a start outlives the call that gave up waiting, and the owner is
    /// there for the repeat though others needed a place meanwhile.
    func testAStartedOwnerWaitsForTheRepeatOfItsCall() async throws {
        try await modules(3, places: 2, patience: 0.3)
        let host = self.host!, slow = owners[1].module, started = self.started
        let all = Dictionary(uniqueKeysWithValues: owners.map { ($0.module, $0) })
        await host.setStartsOwner { project in
            started.add(project.module)
            if project.module == slow { try await Task.sleep(nanoseconds: 1_000_000_000) }
            return try all[project.module]!.startAgain()
        }
        await host.setPlacePatience(20)
        try await host.take(owners[0].module, holder: "one")
        try await read(0).value
        await host.setPlacePatience(0.3)
        let told = await refusal(read(1))
        XCTAssertTrue(told?.message.contains("is starting") == true, "\(told as Any)")
        await host.setPlacePatience(20)
        try await until { let places = await host.starting; return places.isEmpty && self.owners[1].runs }
        try await read(2).value
        XCTAssertTrue(owners[1].runs)
        try await read(1).value
        XCTAssertEqual(started.all, [0, 1, 2].map { owners[$0].module })
        // Served now, and nobody's: it goes before the others.
        let waiting = await host.newlyStarted
        XCTAssertTrue(waiting.isEmpty)
    }

    /// The server's own look at an owner, `live` of a code_query, is no use.
    func testALookIsNoUse() async throws {
        try await modules(1, places: 1)
        try await read(0).value
        let module = owners[0].module
        let before = await host.ownerUsed[module]
        _ = try await host.ownerHasUnpublishedWrites(module)
        let after = await host.ownerUsed[module]
        XCTAssertNotNil(before)
        XCTAssertEqual(before, after)
    }

    /// One at work keeps its place: the call waits its time and writes nothing.
    func testAPlaceAtWorkIsWaitedForAndThenBusy() async throws {
        try await modules(2, places: 1, patience: 0.5)
        let working = try await work(0)
        let told = await refusal(read(1))
        XCTAssertEqual(told?.status, 503)
        XCTAssertTrue(told?.message.contains("Module0") == true && told?.message.contains("same call again") == true, "\(told as Any)")
        XCTAssertTrue(owners[0].runs)
        XCTAssertEqual(owners[1].arrived, [])
        // A call for the one that runs needs no place.
        let second = read(0)
        try await until { self.owners[0].calls.contains("data") }
        try await second.value
        owners[0].holds = nil
        try await working.value
        try await read(1).value
    }

    /// In the order the calls came; two of one module are one in the line.
    func testTheLineIsServedInItsOrder() async throws {
        try await modules(4, places: 1)
        let working = try await work(0)
        var calls: [Task<Void, Error>] = []
        for (at, index) in [2, 1, 2, 3].enumerated() {
            calls.append(read(index))
            try await until { await self.host.line.reduce(0) { $0 + $1.calls } == at + 1 }
        }
        let waiting = await host.pool().waiting
        XCTAssertEqual(waiting, 3)
        // The first of the two leaves: the module keeps its place for the other.
        calls[0].cancel()
        _ = await calls[0].result
        owners[0].holds = nil
        try await working.value
        for call in calls.dropFirst() { try await call.value }
        XCTAssertEqual(started.all, [0, 2, 1, 3].map { owners[$0].module })
    }

    /// What the Status page draws: calls that came and went between two looks
    /// are in the next one, and a place had at once is no wait.
    func testALookAtThePoolTellsTheMostSinceTheLastOne() async throws {
        try await modules(3, places: 2)
        _ = await host.lookAtPool()
        try await read(0).value
        let short = await host.lookAtPool()
        XCTAssertEqual(short.processes.map(\.doing), [.idle])
        XCTAssertEqual([short.mostWorking, short.mostWaiting], [1, 0])
        let quiet = await host.lookAtPool()
        XCTAssertEqual([quiet.mostWorking, quiet.mostWaiting], [0, 0])

        let working = [try await work(0), try await work(1)]
        let third = read(2)
        try await until { await self.host.pool().mostWaiting == 1 }
        owners[0].holds = nil
        owners[1].holds = nil
        for call in working + [third] { try await call.value }
        let full = await host.lookAtPool()
        XCTAssertEqual([full.waiting, full.mostWorking, full.mostWaiting], [0, 2, 1])
    }

    func testAWriteCancelledInTheLineWritesNothing() async throws {
        try await modules(2, places: 1)
        let host = self.host!, module = owners[1].module
        try await host.take(module, holder: "one")
        let working = try await work(0)
        let write = Task { _ = try await host.write(module, "/v1/rename/function", body: Data("{}".utf8), holder: "one") }
        try await until { await host.line.count == 1 }
        write.cancel()
        let ended = await write.result
        XCTAssertThrowsError(try ended.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        let left = await host.line.count
        XCTAssertEqual(left, 0)
        owners[0].holds = nil
        try await working.value
        XCTAssertEqual(owners[1].arrived, [])
    }

    func testTheSixtyFifthIsBusyAtOnce() async throws {
        try await modules(2, places: 1)
        let working = try await work(0)
        let calls = (0..<GhidraHost.lineLimit).map { _ in read(1) }
        try await until { await self.host.line.first?.calls == GhidraHost.lineLimit }
        let began = Date()
        let told = await refusal(read(1))
        XCTAssertEqual(told?.status, 503)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        calls.forEach { $0.cancel() }
        for call in calls { _ = await call.result }
        owners[0].holds = nil
        try await working.value
    }

    /// One that cannot save keeps its place and its writes, the next idlest goes,
    /// and a discard ends it all the same.
    func testAnOwnerThatCannotSaveStays() async throws {
        try await modules(4, places: 2, patience: 0.8)
        owners[0].saveFails = true
        try await read(0).value
        try await read(1).value
        await host.setPlacePatience(20)
        try await read(2).value
        XCTAssertTrue(owners[0].runs)
        XCTAssertFalse(owners[1].runs)
        let working = try await work(2)
        await host.setPlacePatience(0.8)
        let told = await refusal(read(3))
        XCTAssertTrue(told?.message.contains("unable to save its program") == true, "\(told as Any)")
        XCTAssertEqual(owners[0].calls.filter { $0 == "stop" }.count, 1, "asked again no sooner than after a minute")
        let stopped = await host.stop(owners[0].module)
        XCTAssertFalse(stopped)
        XCTAssertTrue(owners[0].runs)
        try await host.take(owners[0].module, holder: "one")
        _ = try await host.release(owners[0].module, by: "one", holder: "one", discard: true)
        XCTAssertFalse(owners[0].runs)
        owners[2].holds = nil
        try await working.value
    }

    /// A call that holds one place gets the one above the most for its second
    /// program, one in the whole server; idle, that one ends at once.
    func testASecondProgramHasAPlaceOfItsOwn() async throws {
        try await modules(3, places: 1, patience: 0.6)
        let host = self.host!, first = try await work(0)
        let source = owners[1].module, other = owners[2].module
        await host.beginCall(source)
        _ = try await host.owner(of: source, second: true)
        var extra = await host.extraOwner
        XCTAssertEqual(extra, source)
        do {
            _ = try await host.owner(of: other, second: true)
            XCTFail("two above the most")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 503) }
        await host.endCall(source)
        try await until("the idle one stays") { !self.owners[1].runs }
        _ = try await host.owner(of: other, second: true)
        extra = await host.extraOwner
        XCTAssertTrue(extra == other || extra == nil)
        owners[0].holds = nil
        try await first.value
    }

    /// An ordinary place that comes free is the extra one's, before the line.
    func testTheExtraOwnerTakesTheFreePlace() async throws {
        try await modules(3, places: 1)
        let host = self.host!, first = try await work(0), source = owners[1].module
        await host.beginCall(source)
        _ = try await host.owner(of: source, second: true)
        let waiting = read(2)
        try await until { await host.line.count == 1 }
        owners[0].holds = nil
        try await first.value
        try await until { await host.extraOwner == nil }
        XCTAssertTrue(owners[1].runs)
        XCTAssertFalse(owners[2].runs, "the place was the extra one's")
        await host.endCall(source)
        try await waiting.value
        XCTAssertTrue(owners[2].runs)
    }

    /// Work that outlives its call waits past a call's time.
    func testWorkNobodyWaitsForIsNotRefused() async throws {
        try await modules(2, places: 1, patience: 0.2)
        let host = self.host!, first = try await work(0), module = owners[1].module
        let work = Task { try await GhidraHost.$waitsForOwner.withValue(true) { _ = try await host.owner(of: module) } }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let waits = await host.line.count
        XCTAssertEqual(waits, 1)
        owners[0].holds = nil
        try await first.value
        try await work.value
    }

    /// What a call has waited before counts; what it worked does not.
    func testTheTimeOfACallIsOneForAllItsWaits() async throws {
        let patience = CallPatience()
        patience.begin()
        patience.begin()
        try await Task.sleep(nanoseconds: 200_000_000)
        patience.end()
        patience.end()
        let waited = patience.spent
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(patience.spent, waited)
        XCTAssertGreaterThanOrEqual(waited, 0.19)

        try await modules(2, places: 1, patience: 60)
        let host = self.host!, first = try await work(0), module = owners[1].module
        await host.setPlacePatience(waited)
        let began = Date()
        let told = await refusal(Task { try await GhidraHost.$patience.withValue(patience) { _ = try await host.owner(of: module) } })
        XCTAssertEqual(told?.status, 503)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        owners[0].holds = nil
        try await first.value
    }

    /// A transfer and a match hold the target themselves, and must not wait for
    /// the place it has: one place, and either of the two running.
    func testATransferAndAMatchDoNotWaitForThemselves() async throws {
        try await modules(2, places: 1, patience: 3, kind: #"""
            "kind": "EC", "ec": {"family": "ite-nds32", "extent": 6, "extent_source": "t", "slice_size": 6,
            "raw_sha256": "", "masked": [], "chip_read": false}
            """#)
        let host = self.host!, source = owners[0].module, target = owners[1].module
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let review = try store.putObject(Data("{}".utf8))
        let artifact = try store.putObject(Data(#"""
            {"script_version": 14, "ghidra": "12.2", "blocks": [], "strings": [], "functions": [], "symbols": [], "types": []}
            """#.utf8))
        for module in [source, target] {
            try store.recordRevision(module: module, reading: AnalysisReading(rev: 0, review: review), artifact: artifact, by: "agent")
        }
        try await host.take(target, holder: "one")
        let calls: [(String, () async throws -> Void)] = [
            ("transfer", { _ = try await host.write(target, "/v1/sibling/transfer", body: Data(#"{"source": "\#(source.hex)"}"#.utf8), holder: "one") }),
            ("match", { _ = try await host.read(target, "/v1/similar/match?source=\(source.hex)", holder: "one") })
        ]
        for (name, call) in calls {
            for running in [0, 1] {
                try await read(running).value
                let before = started.all.count
                var said = ""
                do {
                    try await call()
                    XCTFail("\(name): the stand-in has no program to read")
                } catch let error as GhidraHostError {
                    said = error.message
                    XCTAssertFalse(error.message.hasPrefix("busy"), "\(name), \(running) running: \(error.message)")
                }
                XCTAssertEqual(started.all.dropFirst(before).first, owners[1 - running].module, "\(name), \(running) running: \(said)")
            }
        }
    }

    /// A source still being analysed is waited for, and not called missing.
    func testATransferWaitsForASourceBeingMade() async throws {
        try await modules(1, places: 1)
        let host = self.host!, target = owners[0].module, source = SHA256Digest(data: Data("being made".utf8))
        try await host.take(target, holder: "one")
        await host.pretendToMake(source)
        let call = Task<Void, Error> {
            _ = try await host.write(target, "/v1/sibling/transfer", body: Data(#"{"source": "\#(source.hex)"}"#.utf8), holder: "one")
        }
        let ended = Started()
        Task { _ = await call.result; ended.add(source) }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(ended.all.isEmpty)
        XCTAssertEqual(started.all, [], "the target is not held meanwhile")
        await host.pretendMade(source)
        let told = await refusal(call)
        XCTAssertEqual(told?.status, 404)
    }

    /// What its call has waited before is taken off a create's time.
    func testACreateGetsWhatIsLeftOfItsCall() async throws {
        try await modules(1, places: 1)
        let host = self.host!, blob = Data("MZ being made".utf8), patience = CallPatience()
        await host.pretendToMake(GhidraHost.moduleDigest(of: blob))
        patience.begin()
        try await Task.sleep(nanoseconds: 600_000_000)
        patience.end()
        let began = Date()
        let told = await refusal(Task {
            try await GhidraHost.$patience.withValue(patience) { _ = try await host.create(module: blob, name: "M", patience: 0.7) }
        })
        XCTAssertEqual(told?.status, 503)
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.5)
    }

    /// Ending of itself it is no busy owner: the call waits and starts it anew.
    func testAnOwnerEndingOfItselfIsWaitedFor() async throws {
        try await modules(1, places: 1)
        try await read(0).value
        owners[0].isEnding = true
        let call = read(0)
        try await until { await !self.host.endsItself.isEmpty }
        owners[0].isCutOff = true
        try await Task.sleep(nanoseconds: 300_000_000)
        try await owners[0].kill()
        try await call.value
        XCTAssertEqual(started.all.count, 2)
    }

    /// A job that started an owner leaves it to whoever has called it meanwhile.
    func testAJobsStopLeavesAModuleAtWork() async throws {
        try await modules(1, places: 1)
        try await read(0).value
        await host.beginCall(owners[0].module)
        await host.stopUnlessAtWork(owners[0].module)
        XCTAssertTrue(owners[0].runs)
        await host.endCall(owners[0].module)
        await host.stopUnlessAtWork(owners[0].module)
        XCTAssertFalse(owners[0].runs)
    }

    /// One that does not say whether it holds a type may hold it.
    func testAnOwnerThatCannotBeAskedCountsAsAHolder() async throws {
        try await modules(2, places: 2)
        try await read(0).value
        let bits = GhidraHost.typeGroup(try await host.project(owners[0].module).state())
        let holders = try await host.writersWayOtherHolders(["A", "B"], archive: [:], module: owners[1].module, bits: bits)
        XCTAssertEqual(holders, ["A": ["Module0 (could not be asked)"], "B": ["Module0 (could not be asked)"]])
        XCTAssertEqual(owners[0].calls.filter { $0 == "type" }, [], "a GET the stand-in has not got")
        let counted = await host.atWork(owners[0].module)
        XCTAssertFalse(counted, "the count is given back")
    }

    /// Who has left is asked before the first write of a call, and not after it.
    func testAClientThatLeftIsNotHeardOnceAWriteIsSent() {
        let outer = Leaving(gone: { true }, outer: nil), inner = Leaving(gone: nil, outer: outer)
        XCTAssertTrue(inner.hasLeft)
        inner.write()
        XCTAssertFalse(inner.hasLeft)
        XCTAssertFalse(outer.hasLeft)
        XCTAssertFalse(Leaving(gone: nil, outer: outer).hasLeft)
    }

    /// A start that fails is told to all that waited for it, and frees the place.
    func testAFailedStartFreesThePlace() async throws {
        try await modules(2, places: 1)
        let broken = owners[0].module, owner = owners[1]
        await host.setStartsOwner { project in
            if project.module == broken { throw GhidraHostError(.owner, "the owner exited before serving") }
            return try owner.startAgain()
        }
        let one = read(0), two = read(0)
        let told = [await refusal(one), await refusal(two)]
        XCTAssertTrue(told.allSatisfy { $0?.message.contains("exited before serving") == true }, "\(told)")
        try await read(1).value
    }
}

private extension GhidraHost {
    func pretendToMake(_ module: SHA256Digest) { creating[module] = ModuleMaking(name: "M", task: Task { throw CancellationError() }) }
    func pretendMade(_ module: SHA256Digest) { creating[module] = nil }
}

private final class Started: @unchecked Sendable {
    private let lock = NSLock()
    private var modules: [SHA256Digest] = []
    var all: [SHA256Digest] { lock.withLock { modules } }
    func add(_ module: SHA256Digest) { lock.withLock { modules.append(module) } }
}
