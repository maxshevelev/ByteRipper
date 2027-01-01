import Foundation
import PlatformInterface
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

    /// The numbers of a container of 12 GiB on a machine of 15: file cache
    /// counts as left, and what the machine has left is the most there is.
    func testTheMemoryLeftIsTheContainers() {
        let machine = "MemTotal:       15657780 kB\nMemFree:          255176 kB\nMemAvailable:   10344208 kB\n"
        let stat = "anon 1\ninactive_file 1398329344\nactive_file 53788672\n"
        XCTAssertEqual(LinuxPlatform.memory(machine: machine, limit: "12884901888\n", used: "5464354816\n", stat: stat),
                       SystemMemory(total: 12_884_901_888, available: 12_884_901_888 - 5_464_354_816 + 1_452_118_016))
        let whole = SystemMemory(total: 15_657_780 << 10, available: 10_344_208 << 10)
        XCTAssertEqual(LinuxPlatform.memory(machine: machine, limit: "max\n", used: "5464354816\n", stat: stat), whole)
        XCTAssertEqual(LinuxPlatform.memory(machine: machine, limit: nil, used: nil, stat: nil), whole)
        XCTAssertEqual(LinuxPlatform.memory(machine: machine, limit: "12884901888", used: "1", stat: "")?.available, 10_344_208 << 10)
        XCTAssertEqual(LinuxPlatform.memory(machine: machine, limit: "1000", used: "2000", stat: "")?.available, 0)
        XCTAssertNil(LinuxPlatform.memory(machine: "", limit: "1000", used: "1", stat: ""))
    }

    func testTheProcessorTimeIsTheContainersWithItsLimit() {
        let stat = "usage_usec 12500000\nuser_usec 9000000\nsystem_usec 3500000\n"
        XCTAssertEqual(LinuxPlatform.processor(stat: stat, limit: "max 100000\n", processors: 8), SystemProcessor(used: 12.5, processors: 8))
        XCTAssertEqual(LinuxPlatform.processor(stat: stat, limit: "250000 100000\n", processors: 8)?.processors, 2.5)
        XCTAssertEqual(LinuxPlatform.processor(stat: stat, limit: nil, processors: 8)?.processors, 8)
        XCTAssertNil(LinuxPlatform.processor(stat: nil, limit: nil, processors: 8))
    }

    func testAProcesssUseIsReadPastANameWithBracketsInIt() {
        let stat = "93 (a (b) c) S 42 93 93 0 -1 4194304 10 0 0 0 250 50 0 0 20 0 1 0 100 1000 200"
        XCTAssertEqual(LinuxPlatform.usage(stat: stat, memory: "1000 200 30 1 0 90 0", ticks: 100, page: 4096),
                       ProcessUsage(processor: 3, resident: 200 * 4096))
        XCTAssertNil(LinuxPlatform.usage(stat: "93", memory: "1000 200", ticks: 100, page: 4096))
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
