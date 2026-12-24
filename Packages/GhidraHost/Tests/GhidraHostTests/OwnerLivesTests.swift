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

    func testAGonePidIsNoOwner() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        let record = OwnerRecord(pid: process.processIdentifier, port: 1, startedAt: "")
        XCTAssertFalse(GhidraHost.ownerLives(record, of: project))
    }
}
