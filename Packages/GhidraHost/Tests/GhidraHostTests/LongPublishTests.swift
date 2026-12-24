import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// TOOL_CONTRACTS §8.6, P16: a client's publish, dry run or done answers in
/// time while the work goes on. In memory: the work is a stand-in that ends
/// when the test says so, so no Ghidra and no project is needed.
final class LongPublishTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private let module = SHA256Digest(data: Data([1]))

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LongPublishTests-\(UUID().uuidString)", isDirectory: true)
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), holder: "local"),
                          writer: try ContentStore(root: directory.appendingPathComponent("store")))
        await host.setPublishPatience(0.3)
        await host.hold(module, by: "one")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// A work that waits to be let go, and counts how often it was started.
    private actor Gate {
        private(set) var started = 0
        private(set) var publishers: [RevisionPublisher?] = []
        private var open = false
        private var failure: GhidraHostError?

        func go(failing: GhidraHostError? = nil) { failure = failing; open = true }
        func shut() { open = false; failure = nil }

        func work(revision: Int? = 7) async throws -> GhidraHost.WorkAnswer {
            started += 1
            publishers.append(GhidraHost.publisher)
            let number = started
            while !open { try await Task.sleep(nanoseconds: 10_000_000) }
            if let failure { throw failure }
            return .init(data: Data(#"{"made":\#(number)}"#.utf8), revision: revision)
        }
    }

    private let publish = GhidraHost.ClientPublish.publish(by: "agent", reasons: [:])
    private let done = GhidraHost.ClientPublish.done(by: "agent")
    private let dryRun = GhidraHost.ClientPublish.dryRun(reasons: [:])

    private func call(_ what: GhidraHost.ClientPublish, by holder: String = "one", _ gate: Gate) async throws -> [String: Any] {
        let data = try await host.clientWork(module, what, holder: holder) { try await gate.work() }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func refusal(_ what: GhidraHost.ClientPublish, by holder: String = "one", _ gate: Gate,
                         line: UInt = #line) async -> GhidraHostError? {
        do {
            _ = try await call(what, by: holder, gate)
            XCTFail("not refused", line: line)
        } catch let error as GhidraHostError { return error } catch { XCTFail("\(error)", line: line) }
        return nil
    }

    private func ended() async throws {
        for _ in 0..<200 {
            if await host.idle(module) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("the work never ended")
    }

    func testALongPublishIsRunningAndTheRepeatJoinsIt() async throws {
        let gate = Gate()
        let first = await refusal(publish, gate)
        XCTAssertEqual(first?.code, "publish_running")
        XCTAssertEqual(first?.status, 503)
        let repeated = Task { try await self.host.clientWork(self.module, self.publish, holder: "one") { try await gate.work() } }
        try await Task.sleep(nanoseconds: 100_000_000)
        await gate.go()
        _ = try await repeated.value
        let started = await gate.started
        XCTAssertEqual(started, 1)
        let kept = await host.keptAnswers.count
        XCTAssertEqual(kept, 0, "the repeat received it")
    }

    func testAnAnswerNobodyReceivedIsGivenOnceAndSaysSo() async throws {
        let gate = Gate()
        _ = await refusal(publish, gate)
        await gate.go()
        try await ended()
        let kept = try await call(publish, gate)
        XCTAssertEqual(kept["made"] as? Int, 1)
        let note = try XCTUnwrap(kept["kept"] as? [String: Any])
        XCTAssertNotNil(note["planned"])
        let anew = try await call(publish, gate)
        XCTAssertEqual(anew["made"] as? Int, 2)
        XCTAssertNil(anew["kept"])
    }

    func testAKeptRefusalSaysWhenItWasPlannedAndTheNextCallPlansAnew() async throws {
        let gate = Gate()
        _ = await refusal(publish, gate)
        await gate.go(failing: GhidraHostError(.refused, "replaces a type", status: 409, code: "replaces_type"))
        try await ended()
        let kept = await refusal(publish, gate)
        XCTAssertEqual(kept?.code, "replaces_type")
        XCTAssertEqual(kept?.status, 409)
        XCTAssertTrue(kept?.message.contains("planned at") == true, kept?.message ?? "")
        await gate.go()
        let anew = try await call(publish, gate)
        XCTAssertEqual(anew["made"] as? Int, 2)
    }

    func testAnotherCallMeanwhileIsRunningAndStartsNothing() async throws {
        let gate = Gate(), other = Gate()
        _ = await refusal(publish, gate)
        for what in [done, dryRun, .publish(by: "agent", reasons: ["e": "why"])] {
            let refused = await refusal(what, other)
            XCTAssertEqual(refused?.code, "publish_running", what.words)
        }
        let stranger = await refusal(dryRun, by: "two", other)
        XCTAssertEqual(stranger?.code, "publish_running")
        let publishing = await refusal(publish, by: "two", other)
        XCTAssertTrue(publishing?.message.contains("in work by one") == true, "the right is asked before")
        for call in ["discard", "forget"] {
            do {
                if call == "discard" { _ = try await host.release(module, by: nil, holder: "one", discard: true) }
                else { try await host.refuseWhilePublishing(module) }
                XCTFail(call)
            } catch let error as GhidraHostError { XCTAssertEqual(error.code, "publish_running", call) }
        }
        let started = await other.started
        XCTAssertEqual(started, 0)
        await gate.go()
        try await ended()
    }

    func testADryRunHoldsUpNobodyAndAHolderHasOne() async throws {
        let gate = Gate(), quick = Gate()
        await quick.go()
        _ = await refusal(dryRun, by: "two", gate)
        _ = try await call(publish, quick)
        _ = try await call(dryRun, quick)
        let second = await refusal(.dryRun(reasons: ["e": "why"]), by: "two", quick)
        XCTAssertEqual(second?.code, "publish_running")
        await gate.go()
        try await ended()
    }

    /// Others' dry runs asked for after the publish do not come before it.
    func testTwoOthersDryRunsAfterAPublishStartNothing() async throws {
        let gate = Gate(), others = Gate()
        _ = await refusal(dryRun, by: "early", gate)
        _ = await refusal(publish, gate)
        for holder in ["two", "three"] {
            let refused = await refusal(dryRun, by: holder, others)
            XCTAssertEqual(refused?.code, "publish_running", holder)
        }
        let started = await others.started
        XCTAssertEqual(started, 0)
        await gate.go()
        try await ended()
    }

    func testADoneIsJoinedAndItsAnswerKeptAfterTheModuleWasGivenBack() async throws {
        let gate = Gate()
        _ = await refusal(done, gate)
        await host.letGo(module)
        let before = await refusal(done, gate)
        XCTAssertEqual(before?.code, "publish_running", "joined before the right is asked")
        await host.hold(module, by: "two")
        await gate.go()
        try await ended()
        let kept = try await call(done, gate)
        XCTAssertNotNil(kept["kept"], "another holder's take drops nothing")
        let after = await refusal(done, gate)
        XCTAssertTrue(after?.message.contains("in work by two") == true)
    }

    func testAWriteOrAnotherPublishOfTheHolderDropsAKeptAnswer() async throws {
        let gate = Gate()
        _ = await refusal(publish, gate)
        await gate.go()
        try await ended()
        await host.noteActivity(module, holder: "one", call: "set/comment", kind: .read)
        var left = await host.keptAnswers.count
        XCTAssertEqual(left, 1, "a read drops nothing")
        await host.noteActivity(module, holder: "one", call: "set/comment", kind: .write)
        left = await host.keptAnswers.count
        XCTAssertEqual(left, 0)

        await gate.shut()
        _ = await refusal(publish, gate)
        await gate.go()
        try await ended()
        _ = try await call(done, gate)
        left = await host.keptAnswers.count
        XCTAssertEqual(left, 0)
    }

    func testAClientThatHungUpLeavesItsAnswerKept() async throws {
        let gate = Gate()
        await host.setPublishPatience(20)
        let gone = Flag()
        let call = Task {
            try await GhidraHost.$callerGone.withValue({ gone.isSet }) {
                try await self.host.clientWork(self.module, self.publish, holder: "one") { try await gate.work() }
            }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        gone.set()
        await gate.go()
        do { _ = try await call.value; XCTFail("it had gone") } catch {}
        try await ended()
        let kept = try await self.call(publish, gate)
        XCTAssertNotNil(kept["kept"])
    }

    /// P17: the account that started the work, not of a repeat that joined it.
    func testTheWorkKeepsThePublisherOfTheCallThatStartedIt() async throws {
        let gate = Gate()
        let first = RevisionPublisher.agent(of: "anna", token: "a"), second = RevisionPublisher.agent(of: "ben", token: "b")
        await GhidraHost.$publisher.withValue(first) { _ = await self.refusal(self.publish, gate) }
        await gate.go()
        _ = try await GhidraHost.$publisher.withValue(second) { try await self.call(self.publish, gate) }
        let publishers = await gate.publishers
        XCTAssertEqual(publishers, [first])
    }

    func testHowThePublishStandsAndEnded() async throws {
        let gate = Gate()
        var report = await host.publishReport(module)
        XCTAssertNil(report)
        _ = await refusal(publish, gate)
        report = await host.publishReport(module)
        XCTAssertEqual(report?.state, "running")
        XCTAssertNotNil(report?.phase)
        await gate.go()
        try await ended()
        report = await host.publishReport(module)
        XCTAssertEqual(report?.state, "stored")
        XCTAssertEqual(report?.revision, 7)
        let kept = await host.keptAnswers.count
        XCTAssertEqual(kept, 1, "reading it uses up no kept answer")
    }

    func testACloseBeforeTheJournalEndsTheWorkAndSaysSo() async throws {
        let gate = Gate()
        await host.setPublishPatience(20)
        let running = Task { await self.refusal(self.publish, gate) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let closing = Task { try await self.host.closeLease(self.module, by: "admin") }
        try await Task.sleep(nanoseconds: 100_000_000)
        // The owner stopped under it: its call fails with words of its own.
        await gate.go(failing: GhidraHostError(.owner, "the owner does not answer"))
        let told = await running.value
        XCTAssertTrue(told?.message.contains("closed by admin") == true, told?.message ?? "")
        _ = try await closing.value
        let kept = await host.keptAnswers.count
        XCTAssertEqual(kept, 0)
    }

    func testACloseAfterTheJournalWaitsForThePublish() async throws {
        await host.stands(module, .init(phase: .storing))
        let closing = Task { try await self.host.closeLease(self.module, by: "admin") }
        try await Task.sleep(nanoseconds: 200_000_000)
        var held = await host.workLease(module)
        XCTAssertNotNil(held, "the publish is waited for")
        await host.stands(module, nil)
        _ = try await closing.value
        held = await host.workLease(module)
        XCTAssertNil(held)
    }

    func testACloseWhileAStepStaysOpenIsBusyAndNamesIt() async throws {
        await host.leaveOpen(module, step: .project)
        do {
            _ = try await host.closeLease(module, by: "admin")
            XCTFail("the project was put away")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 503)
            XCTAssertTrue(error.message.contains("project"), error.message)
        }
        let held = await host.workLease(module)
        XCTAssertEqual(held?.holder, "one")
        do {
            _ = try await host.release(module, by: nil, holder: "one", discard: true)
            XCTFail("the project was put away")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 503) }
    }

    /// The count and the giving back are one step: a write that waited for it
    /// has no right any more.
    func testAWriteThatWaitedForTheGivingBackIsRefused() async throws {
        let host = host!, module = module
        let given = Task {
            try await host.holdingWrites(module) {
                try await Task.sleep(nanoseconds: 200_000_000)
                await host.letGo(module)
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        try await host.waitForHold(module)
        do {
            try await host.requireLease(module, holder: "one")
            XCTFail("it still had the right")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 409) }
        try await given.value
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }
}

private extension GhidraHost {
    func hold(_ module: SHA256Digest, by holder: String) {
        leaseBook.leases[module.hex] = WorkLease(holder: holder, since: "2026-12-24T00:00:00Z")
    }

    func letGo(_ module: SHA256Digest) { leaseBook.leases[module.hex] = nil }

    func idle(_ module: SHA256Digest) -> Bool { publishes[module] == nil && !dryRuns.keys.contains { $0.module == module } }

    func stands(_ module: SHA256Digest, _ progress: PublishProgress?) { publishing[module] = progress }

    func leaveOpen(_ module: SHA256Digest, step: PublishJournal.Step) {
        unfinished[module] = UnfinishedPublish(step: step.rawValue, reason: "the disk is full", rev: 3)
    }
}
