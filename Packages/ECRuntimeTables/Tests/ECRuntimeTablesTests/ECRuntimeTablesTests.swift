import ECRuntimeData
import ECRuntimeTables
import Foundation
import LocalizedText
import ToolModuleCore
import XCTest

/// A place to link to, for the tests: an address in the code.
struct Place: DetailTableTarget {
    let address: UInt64
    func followHint(in language: AppLanguage) -> String { "" }
}

/// The run-time data as the built-in parser reads it: the values, the log,
/// and the review's links only where the store has a review.
final class ECRuntimeTablesTests: XCTestCase {
    typealias Layout = ECRuntimeData.Layout

    func runtime(firmware: String = ECEventTable.legionNMD562, _ edit: (inout [UInt8]) -> Void) throws -> ECRuntimeData {
        var bytes = [UInt8](repeating: 0xFF, count: Layout.chipSize)
        edit(&bytes)
        return try XCTUnwrap(ECRuntimeData(chipRead: Data(bytes), firmware: firmware))
    }

    func make(_ runtime: ECRuntimeData, started: Bool?, only: ECRuntimeData.AreaKind? = nil,
                links: [Int: [DetailTable<Place>.Link]] = [:], in language: AppLanguage) -> [DetailTable<Place>] {
        ECRuntimeTables.tables(ECRuntimeReport(runtime, started: started, in: language), only: only, links: links, in: language)
    }

    func testTheValuesAndTheLog() throws {
        let read = try runtime { bytes in
            bytes[Layout.bootRetries] = 3
            bytes[Layout.hostFlags] = 0
            bytes[Layout.eventLog...(Layout.eventLog + 7)] = [0, 0xFC, 0, 0, 4, 0x20, 0x41, 0][...]
        }
        let tables = make(read, started: true, in: .english)
        XCTAssertEqual(tables.count, 2)
        XCTAssertEqual(tables[0].rows.map { $0.map(\.text) }, [
            ["EC started", "Yes", "The EC has started from this flash"],
            ["Board", "Lenovo Legion, NM-D562 or NM-D563", "A known build of the firmware"],
            ["Boot retry counter", "3", "The BIOS did not confirm the last power-ons"],
            ["Host flags", "0x00", "Settings change from the OS: not allowed"],
            ["Auto power-on", "0xFF (erased)", "Not armed"]])
        XCTAssertEqual(tables[1].rows.map { $0.map(\.text) }, [
            ["1.", "0xFC", "EC start after power reached the EC, or the second record of one start (probably)", ""],
            ["2.", "0x20", "The GPU stopped answering temperature reads in S0", "Processor 65 °C"]])
        XCTAssertEqual(tables[1].note, "2 of 32 records written")
        XCTAssertTrue(tables[1].rowInfo[1]?.help.text.contains("The EC resets itself.") == true)
        XCTAssertTrue(tables[1].rowInfo.allSatisfy { $0?.links.isEmpty == true }, "no review, no links")
    }

    func testOneAreaAndTheReviewsLinks() throws {
        let read = try runtime { $0[Layout.bootRetries] = 1 }
        let link = DetailTable<Place>.Link("Writes 0x71CE", target: Place(address: 0x71CE))
        let tables = make(read, started: true, only: .bootRetries,
                                                links: [Layout.bootRetries: [link]], in: .english)
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables[0].rows.map { $0[0].text }, ["Boot retry counter"])
        XCTAssertEqual(tables[0].rowInfo[0]?.links, [link])
    }

    /// NM-D711: its own codes, the pair as one event, the boot watchdog
    /// instead of the counter.
    func testNMD711() throws {
        let read = try runtime(firmware: ECEventTable.legionNMD711) { bytes in
            bytes[Layout.eventLog...(Layout.eventLog + 7)] = [0, 0x66, 0, 0, 4, 0x01, 0, 0][...]
            bytes[Layout.bootWatchdog] = 0x01
        }
        let tables = make(read, started: nil, in: .english)
        XCTAssertEqual(tables[0].rows.map { $0[0].text }, ["Board", "Host flags", "Boot watchdog", "Auto power-on"])
        XCTAssertEqual(tables[0].rows[2].map(\.text), ["Boot watchdog", "0x01", "Armed by the host"])
        XCTAssertEqual(tables[1].rows.map { $0[1].text }, ["0x66 + 0x01"])
        XCTAssertEqual(tables[1].note, "2 of 28 records written")
        let watchdog = make(read, started: nil, only: .bootWatchdog, in: .english)
        XCTAssertEqual(watchdog.map { $0.rows.count }, [1])
    }
}
