import XCTest
@testable import GhidraHost

/// The log the console's Activity page reads: numbered, kept across a
/// restart, two weeks long, pruned at most once a day.
final class ActivityLogTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ActivityLog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A clock the test moves.
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    func testEventsAreNumberedAndAReaderAsksForWhatCameAfter() throws {
        let log = try ActivityLog(database: testDatabase(in: directory))
        log.append(.init(kind: ActivityLog.Kind.leaseTake, module: "aa", name: "CpuPei", holder: "local MCP"))
        let second = log.append(.init(kind: ActivityLog.Kind.publish, module: "aa", name: "CpuPei",
                                      holder: "local MCP", revision: 6))
        XCTAssertEqual(second.seq, 2)
        XCTAssertFalse(second.at.isEmpty)
        XCTAssertEqual(log.events().map(\.kind), [ActivityLog.Kind.leaseTake, ActivityLog.Kind.publish])
        XCTAssertEqual(log.events(after: 1).map(\.revision), [6])
        XCTAssertEqual(log.events(after: 0, limit: 1).map(\.seq), [2], "the newest when there are more")
    }

    func testARestartedServerReadsTheLogAndNumbersOn() throws {
        let first = try ActivityLog(database: testDatabase(in: directory))
        first.append(.init(kind: ActivityLog.Kind.serverStart, version: "v0.10-686", commit: "746207a7", pid: 1))
        let again = try ActivityLog(database: testDatabase(in: directory))
        XCTAssertEqual(again.events().map(\.version), ["v0.10-686"])
        XCTAssertEqual(again.append(.init(kind: ActivityLog.Kind.serverStop)).seq, 2)
        XCTAssertEqual(again.last(of: [ActivityLog.Kind.serverStart, ActivityLog.Kind.serverStop])?.kind,
                       ActivityLog.Kind.serverStop)
    }

    func testTwoWeeksAreKeptAndTheLogIsPrunedAtMostOnceADay() throws {
        let clock = Clock()
        let start = clock.now
        let day: TimeInterval = 86_400
        func at(_ offset: TimeInterval) throws -> ActivityLog {
            clock.now = start.addingTimeInterval(offset)
            return try ActivityLog(database: testDatabase(in: directory), now: { clock.now })
        }
        try at(0).append(.init(kind: ActivityLog.Kind.leaseTake, module: "old"))
        try at(2 * day).append(.init(kind: ActivityLog.Kind.leaseTake, module: "recent"))
        // Opened just before "old" turns two weeks: nothing to drop yet.
        let running = try at(14 * day - 3_600)
        XCTAssertEqual(running.events().map(\.module), ["old", "recent"])
        // Two hours on "old" is past two weeks, but this log was pruned two hours ago: kept.
        clock.now = start.addingTimeInterval(14 * day + 3_600)
        XCTAssertEqual(running.append(.init(kind: ActivityLog.Kind.publish, module: "new")).seq, 3)
        XCTAssertEqual(running.events().map(\.module), ["old", "recent", "new"])
        // A day after that pruning, the next event takes it out.
        clock.now = start.addingTimeInterval(15 * day)
        running.append(.init(kind: ActivityLog.Kind.publish, module: "newer"))
        XCTAssertEqual(running.events().map(\.module), ["recent", "new", "newer"])
        // Every event pruned at a start: the next is numbered on, not from 1 again.
        XCTAssertEqual(try at(40 * day).events(), [])
        XCTAssertEqual(try at(40 * day + 60).append(.init(kind: ActivityLog.Kind.serverStart)).seq, 5, "numbers are never reused")
    }

    /// The log an earlier build kept in a file is taken in once, with its
    /// numbers; a line cut short does not stop the rest.
    func testTheEarlierBuildsFileIsTakenInOnce() throws {
        let file = directory.appendingPathComponent("events.jsonl")
        let at = ISO8601DateFormatter().string(from: Date())
        try Data("""
            {"at":"\(at)","kind":"server_start","seq":7,"version":"v1"}
            {"at":"\(at)","kind":"publish","revision":3,"seq":8}
            {"at":"\(at)","ki
            """.utf8).write(to: file)
        let log = try ActivityLog(database: testDatabase(in: directory), earlier: file)
        XCTAssertEqual(log.events().map(\.seq), [7, 8])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the file is deleted")
        XCTAssertEqual(log.append(.init(kind: ActivityLog.Kind.serverStop)).seq, 9)
        let again = try ActivityLog(database: testDatabase(in: directory), earlier: file)
        XCTAssertEqual(again.events().map(\.seq), [7, 8, 9])
        XCTAssertEqual(again.lastNumber, 9)
    }

    /// Every event of the file pruned: its last number stands beside it.
    func testAnEmptyEarlierLogIsNumberedOn() throws {
        try "2026-12-01T00:00:00Z\n41\n".write(to: directory.appendingPathComponent("events.pruned"),
                                               atomically: true, encoding: .utf8)
        let log = try ActivityLog(database: testDatabase(in: directory), earlier: directory.appendingPathComponent("events.jsonl"))
        XCTAssertEqual(log.events(), [])
        XCTAssertEqual(log.append(.init(kind: ActivityLog.Kind.serverStart)).seq, 42)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("events.pruned").path))
    }
}
