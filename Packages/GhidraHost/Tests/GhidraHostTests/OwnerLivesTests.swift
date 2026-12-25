import CodeAnalysis
import Foundation
import PlatformKit
import XCTest
@testable import GhidraHost

/// A recorded owner is the module's owner only while its pid runs that owner:
/// pids are given out again, and in a container started anew the old owner's
/// pid is often a thread of the server itself.
final class OwnerLivesTests: XCTestCase {
    private let project = GhidraProject(root: FileManager.default.temporaryDirectory,
                                        module: SHA256Digest(data: Data("owner lives".utf8)))

    func testAPidRunningSomethingElseIsNoOwner() {
        let record = OwnerRecord(pid: getpid(), port: 1, startedAt: "")
        XCTAssertFalse(GhidraHost.ownerLives(record, of: project), "this test process is alive but no owner")
    }

    func testTheModulesOwnerLives() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `sh -c` keeps the words after the script in its command line, as
        // an owner's java keeps its arguments.
        process.arguments = ["-c", "sleep 30; :", "Owner", "--module", project.module.hex]
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        // Started, but not yet the program: its command line is still empty.
        for _ in 0..<200 where Platform.commandLine(of: process.processIdentifier)?.contains("--module") != true {
            usleep(20_000)
        }
        let record = OwnerRecord(pid: process.processIdentifier, port: 1, startedAt: "")
        XCTAssertTrue(GhidraHost.ownerLives(record, of: project))

        let other = GhidraProject(root: project.folder.deletingLastPathComponent(),
                                  module: SHA256Digest(data: Data("another module".utf8)))
        XCTAssertFalse(GhidraHost.ownerLives(record, of: other), "another module's owner is not this one's")
    }

    /// Issue 875edd4a: Ghidra exporting for a publish answers nothing. The count
    /// in the folder is of its last save; the writes since are in its record.
    func testASilentOwnersWritesSinceItsSaveAreHeld() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OwnerLives-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = GhidraProject(root: root.appendingPathComponent("projects"), module: project.module)
        try FileManager.default.createDirectory(at: kept.folder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 30; :", "Owner", "--module", kept.module.hex]
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        for _ in 0..<200 where Platform.commandLine(of: process.processIdentifier)?.contains("--module") != true {
            usleep(20_000)
        }
        // Nothing listens on port 1: it lives and says nothing.
        try JSONEncoder().encode(OwnerRecord(pid: process.processIdentifier, port: 1, startedAt: "")).write(to: kept.ownerURL)
        try kept.write(ProjectState(
            schema: 1, project: "p", module: .init(sha256: kept.module.hex, size: 1, name: "Silent", kind: "PE32", bits: 64),
            program: "Silent", madeWith: .init(ghidra: "12", passes: []), createdAt: "", reviewed: true,
            published: .init(artifact: "", recipe: "", at: "", writes: 5)))
        let host = GhidraHost(configuration: .init(projectsRoot: root.appendingPathComponent("projects"), holder: "OwnerLivesTests"),
                              writer: try ContentStore(root: root.appendingPathComponent("store")))
        func holds(saved: Int, record: String?) async throws -> Bool {
            try Data("\(saved)".utf8).write(to: kept.folder.appendingPathComponent("writes"))
            let url = kept.folder.appendingPathComponent("write-record")
            try? FileManager.default.removeItem(at: url)
            if let record { try Data(record.utf8).write(to: url) }
            return await host.holdsUnpublishedWrites(kept.module)
        }
        let since = try await holds(saved: 5, record: #"{"run":"r","number":6,"writes":[{"number":6}]}"#)
        XCTAssertTrue(since, "a write since the save")
        let none = try await holds(saved: 5, record: #"{"run":"r","number":5,"writes":[]}"#)
        XCTAssertFalse(none, "all of it published")
        let saved = try await holds(saved: 7, record: nil)
        XCTAssertTrue(saved, "saved and not published")
        let unread = try await holds(saved: 5, record: "{")
        XCTAssertTrue(unread, "a record that cannot be read may hold some")
    }

    func testAGonePidIsNoOwner() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        let record = OwnerRecord(pid: process.processIdentifier, port: 1, startedAt: "")
        XCTAssertFalse(GhidraHost.ownerLives(record, of: project))
    }
}
