import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS M13: a new module's analysis holds up the calls for that
/// module and nothing else, and one analysis runs at a time. A stand-in for
/// Ghidra's `analyzeHeadless` — a script that waits for a file — is enough:
/// no Ghidra, no project of a real module.
final class GhidraHostCreateHoldsNothingTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!

    /// Marks its start, waits for `go` (20 s at most), then leaves a project
    /// file. Two at once leave `overlap`.
    private let script = """
    #!/bin/sh
    base="$(cd "$(dirname "$0")/../.." && pwd)"
    mkdir "$base/running" 2>/dev/null || touch "$base/overlap"
    echo run >> "$base/runs"
    n=0
    while [ ! -f "$base/go" ] && [ $n -lt 200 ]; do sleep 0.1; n=$((n+1)); done
    touch "$1/module.gpr"
    rmdir "$base/running" 2>/dev/null
    echo done >> "$base/done"
    exit 0
    """

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCreate-\(UUID().uuidString)", isDirectory: true)
        let support = directory.appendingPathComponent("ghidra/support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let program = support.appendingPathComponent("analyzeHeadless")
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               ghidraHome: directory.appendingPathComponent("ghidra"),
                                               holder: "GhidraHostCreateHoldsNothingTests"),
                          writer: try ContentStore(root: directory.appendingPathComponent("store")))
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func image(_ byte: UInt8) -> Data { Data("MZ".utf8) + Data(repeating: byte, count: 0x100) }

    private func lines(_ name: String) -> Int {
        ((try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? "")
            .split(separator: "\n").count
    }

    private func has(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }

    private func go() throws { try Data().write(to: directory.appendingPathComponent("go")) }

    /// Not from the host: a host that is held could not answer.
    private func untilRunning() async throws {
        for _ in 0..<100 where !has("runs") { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(has("runs"), "the analysis never started")
    }

    func testTheCatalogueAnswersWhileAModuleIsAnalysed() async throws {
        let host = host!, image = image(1)
        let made = Task { try await host.create(module: image, name: "Large", uefi: false) }
        try await untilRunning()
        _ = try await host.catalog(CatalogQuery(subject: .all))
        _ = try await host.listModules()
        XCTAssertFalse(has("done"), "the answers waited for the analysis")
        try go()
        let state = try await made.value
        XCTAssertEqual(state.module.name, "Large")
    }

    func testTwoCreatesOfOneModuleAreOneAnalysis() async throws {
        let host = host!, image = image(2)
        let first = Task { try await host.create(module: image, name: "One", uefi: false) }
        try await untilRunning()
        let second = Task { try await host.create(module: image, name: "Again", uefi: false) }
        try await Task.sleep(nanoseconds: 300_000_000)
        try go()
        let one = try await first.value, two = try await second.value
        XCTAssertEqual(one.project, two.project)
        XCTAssertEqual(lines("runs"), 1)
    }

    func testAnalysesOfTwoModulesRunOneAfterTheOther() async throws {
        let host = host!, first = image(3), second = image(4)
        let one = Task { try await host.create(module: first, name: "One", uefi: false) }
        try await untilRunning()
        let two = Task { try await host.create(module: second, name: "Two", uefi: false) }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(lines("runs"), 1, "the second waits for the first")
        try go()
        _ = try await (one.value, two.value)
        XCTAssertEqual(lines("runs"), 2)
        XCTAssertFalse(has("overlap"))
    }

    /// A call for the module itself waits and is answered, not told that
    /// there is no such module; one whose maker hung up is made all the same.
    func testATakeOfAModuleBeingMadeWaitsForIt() async throws {
        let host = host!, image = image(5)
        let made = Task { try await host.create(module: image, name: "Large", uefi: false) }
        try await untilRunning()
        let taken = Task { try await host.take(GhidraHost.moduleDigest(of: image), holder: "agent") }
        made.cancel()
        try await Task.sleep(nanoseconds: 300_000_000)
        try go()
        let lease = try await taken.value
        XCTAssertEqual(lease.holder, "agent")
    }

    /// Both waited for the module and found no lease before it: one holds it.
    func testTwoHoldersWaitingForAModuleDoNotBothTakeIt() async throws {
        let host = host!, image = image(7)
        let made = Task { try await host.create(module: image, name: "Large", uefi: false) }
        try await untilRunning()
        let module = GhidraHost.moduleDigest(of: image)
        let takes = ["one", "two"].map { holder in
            Task { () -> String? in try? await host.take(module, holder: holder).holder }
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        try go()
        _ = try await made.value
        var held: [String] = []
        for take in takes { if let holder = await take.value { held.append(holder) } }
        XCTAssertEqual(held.count, 1, "\(held)")
        let lease = await host.workLease(module)
        XCTAssertEqual(lease?.holder, held.first)
    }

    /// A caller past its patience is told `busy`; the analysis goes on, and
    /// the same create sent again joins it.
    func testACallPastItsPatienceIsToldBusyAndTheRepeatJoins() async throws {
        let host = host!, image = image(8)
        await host.setMakingPatience(0.3)
        for call in ["create", "take", "read"] {
            do {
                switch call {
                case "create": _ = try await host.create(module: image, name: "Large", uefi: false, patience: 0.3)
                case "take": _ = try await host.take(GhidraHost.moduleDigest(of: image), holder: "agent")
                default: _ = try await host.read(GhidraHost.moduleDigest(of: image), "/v1/profile")
                }
                XCTFail("\(call) was answered before the module was made")
            } catch let error as GhidraHostError {
                XCTAssertEqual(error.status, 503, "\(call): \(error.message)")
                XCTAssertTrue(error.message.contains("send the same call again"), error.message)
            }
        }
        try go()
        _ = try await host.create(module: image, name: "Large", uefi: false)
        XCTAssertEqual(lines("runs"), 1)
    }

    /// A failed analysis is the maker's error and leaves the next one free.
    func testAFailedAnalysisDoesNotHoldTheNext() async throws {
        let program = directory.appendingPathComponent("ghidra/support/analyzeHeadless")
        try Data("#!/bin/sh\nexit 3\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        do {
            _ = try await host.create(module: image(6), name: "Broken", uefi: false)
            XCTFail("a failed analysis made a module")
        } catch let error as GhidraHostError {
            XCTAssertTrue(error.message.contains("exit 3"), error.message)
        }
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try go()
        _ = try await host.create(module: image(6), name: "Broken", uefi: false)
    }

    /// The analysis fails after every create was told `busy`: the next create
    /// hears it, and the one after that starts anew.
    func testAFailureNobodyWaitedForIsTheNextCreatesAnswer() async throws {
        let program = directory.appendingPathComponent("ghidra/support/analyzeHeadless")
        try Data(script.replacingOccurrences(of: "touch \"$1/module.gpr\"", with: "exit 3").utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let host = host!, image = image(9)
        func create() async -> GhidraHostError? {
            do {
                _ = try await host.create(module: image, name: "Late", uefi: false, patience: 0.3)
                return nil
            } catch { return error as? GhidraHostError }
        }
        let early = await create()
        XCTAssertEqual(early?.status, 503)
        try go()
        for _ in 0..<100 {
            if await host.creating[GhidraHost.moduleDigest(of: image)] == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let told = await create()
        XCTAssertTrue(told?.message.contains("exit 3") == true, "\(String(describing: told))")
        XCTAssertEqual(lines("runs"), 1, "the failure is told, not repeated")
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("running"))
        _ = try await host.create(module: image, name: "Late", uefi: false)
        XCTAssertEqual(lines("runs"), 2)
    }

    /// Every place held: the analysis waits in the line, and the owner that
    /// holds the place is asked once, not again and again — each question
    /// would put off its own idle exit. Its end lets the analysis start. The
    /// owner is a process that never answers, which counts as held.
    func testAnAnalysisWaitsForAnOwnersPlaceWithoutAskingAgain() async throws {
        let host = host!, image = image(10), other = SHA256Digest(data: Data([10]))
        let owner = try await standInOwner(other)
        defer { if owner.isRunning { owner.terminate() } }
        await host.setMaxOwners(1)
        // How long it may be silent before it counts as held (P16), well within
        // the time the create is waited for.
        await host.setOwnerSilence(1)
        await host.countRunningOwners()
        try go()
        do {
            _ = try await host.create(module: image, name: "Waits", uefi: false, patience: 4)
            XCTFail("the analysis ran beside the one owner allowed")
        } catch let error as GhidraHostError {
            XCTAssertTrue(error.message.contains("waiting for a Ghidra process"), error.message)
        }
        XCTAssertFalse(has("runs"))
        let asked = await host.ownersAsked[other]
        XCTAssertEqual(asked, 1)
        owner.terminate()
        owner.waitUntilExit()
        _ = try await host.create(module: image, name: "Waits", uefi: false)
        XCTAssertEqual(lines("runs"), 1)
    }

    /// A process that passes for `module`'s owner, with its record. It answers
    /// nothing: nobody listens on port 9 of this machine.
    private func standInOwner(_ module: SHA256Digest) async throws -> Process {
        let project = await host.project(module)
        try FileManager.default.createDirectory(at: project.folder, withIntermediateDirectories: true)
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/bin/sh")
        owner.arguments = ["-c", "while :; do sleep 0.2; done", "owner", "--module", module.hex]
        try owner.run()
        let record = OwnerRecord(pid: owner.processIdentifier, port: 9, startedAt: "2026-12-23T00:00:00Z")
        try JSONEncoder().encode(record).write(to: project.ownerURL)
        return owner
    }

    /// One place is a reviewer's, who keeps calling; the other an owner's that
    /// holds unpublished writes and nobody uses. The reviewer's calls wake the
    /// waiting analysis, and the idle owner is still asked only once.
    func testAReviewersCallsDoNotMakeAnIdleOwnerAskedAgain() async throws {
        let host = host!, image = image(11)
        let reviewed = SHA256Digest(data: Data([11])), idle = SHA256Digest(data: Data([12]))
        let owners = [try await standInOwner(reviewed), try await standInOwner(idle)]
        defer { for owner in owners where owner.isRunning { owner.terminate() } }
        await host.holdForTest(reviewed)
        await host.answerForTest { $0 == idle ? .holdsWrites : .free }
        await host.setMaxOwners(2)
        await host.countRunningOwners()
        try go()
        let made = Task { try await host.create(module: image, name: "Waits", uefi: false) }
        for _ in 0..<8 {
            await host.beginCall(reviewed)
            try await Task.sleep(nanoseconds: 500_000_000)
            await host.endCall(reviewed)
        }
        XCTAssertFalse(has("runs"))
        let asked = await host.ownersAsked[idle]
        XCTAssertEqual(asked, 1)
        // The idle owner's own exit frees its place.
        owners[1].terminate()
        owners[1].waitUntilExit()
        _ = try await made.value
        XCTAssertEqual(lines("runs"), 1)
    }

    /// The one place was given to an owner that then failed to start.
    func testAnOwnerThatFailsToStartGivesItsPlaceToTheAnalysis() async throws {
        let host = host!, image = image(13), other = SHA256Digest(data: Data([13]))
        await host.setMaxOwners(1)
        await host.placeForTest(other, taken: true)
        try go()
        let made = Task { try await host.create(module: image, name: "Waits", uefi: false, patience: 20) }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(has("runs"))
        await host.placeForTest(other, taken: false)
        _ = try await made.value
        XCTAssertEqual(lines("runs"), 1)
    }
}

private extension GhidraHost {
    func holdForTest(_ module: SHA256Digest) { leases[module] = "a reviewer's" }
    func answerForTest(_ answers: @escaping @Sendable (SHA256Digest) -> OwnerAnswer) { ownerAnswers = answers }
    func placeForTest(_ module: SHA256Digest, taken: Bool) {
        if taken { roomTaken.insert(module) } else { roomTaken.remove(module) }
    }
}
