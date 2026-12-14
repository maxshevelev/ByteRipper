import Foundation
import XCTest
@testable import PlatformLinux

/// What `/proc` and a JDK say, read.
final class ProcTests: XCTestCase {
    func testTheParentIsReadPastANameWithBracketsInIt() {
        XCTAssertEqual(LinuxPlatform.parseParent("93 (a (b) c) S 42 93 93 0"), 42)
        XCTAssertNil(LinuxPlatform.parseParent("93"))
    }

    func testThePortIsThatOfTheProcesssOwnListeningSocket() {
        let table = """
          sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
           0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 111 1
           1: 0100007F:E777 0100007F:1F90 01 00000000:00000000 00:00000000 00000000     0        0 222 1
           2: 0100007F:E778 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 333 1
        """
        XCTAssertEqual(LinuxPlatform.parsePort(table, sockets: ["222", "333"]), 0xE778)
        XCTAssertNil(LinuxPlatform.parsePort(table, sockets: ["222"]))
    }

    func testAJDKsVersionIsItsFirstNumber() {
        XCTAssertEqual(LinuxPlatform.javaVersion("IMPLEMENTOR=\"x\"\nJAVA_VERSION=\"25.0.1\"\n"), 25)
        XCTAssertNil(LinuxPlatform.javaVersion("IMPLEMENTOR=\"x\"\n"))
    }

    func testATrashedItemSaysWhereItWas() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let trash = root.appendingPathComponent("Trash")
        for text in ["one", "two"] {
            let item = root.appendingPathComponent("a file")
            try Data(text.utf8).write(to: item)
            let moved = try LinuxPlatform.trash(item, into: trash)
            XCTAssertFalse(FileManager.default.fileExists(atPath: item.path))
            XCTAssertEqual(try Data(contentsOf: moved), Data(text.utf8))
            let record = trash.appendingPathComponent("info/\(moved.lastPathComponent).trashinfo")
            XCTAssertTrue(try String(contentsOf: record, encoding: .utf8).contains("/a%20file\n"))
        }
    }
}
