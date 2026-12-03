import ECRuntimeData
import Foundation
import Localization
@testable import UEFITool
import XCTest

/// The run-time data as the built-in parser reads it, in the tables the EC
/// run-time data node shows: the values, and the log a row per record.
final class UEFIECRuntimeTablesTests: XCTestCase {
    typealias Layout = ECRuntimeData.Layout

    func runtime(firmware: String = ECEventTable.legionNMD562, _ edit: (inout [UInt8]) -> Void) throws -> ECRuntimeData {
        var bytes = [UInt8](repeating: 0xFF, count: Layout.chipSize)
        edit(&bytes)
        return try XCTUnwrap(ECRuntimeData(chipRead: Data(bytes), firmware: firmware))
    }

    func testTheValuesAndTheLog() throws {
        let read = try runtime { bytes in
            bytes[Layout.bootRetries] = 3
            bytes[Layout.hostFlags] = 0
            bytes[Layout.eventLog...(Layout.eventLog + 7)] = [0, 0xFC, 0, 0, 4, 0x20, 0x41, 0][...]
        }
        let tables = UEFIECRuntimeTables.tables(read, started: true, in: .english)
        XCTAssertEqual(tables.count, 2)
        XCTAssertEqual(tables[0].rows.map { $0.map(\.text) }, [
            ["EC started", "Yes", "The EC has started from this flash"],
            ["Board", "Lenovo Legion, NM-D562 or NM-D563", "A known build of the firmware"],
            ["Boot retry counter", "3", "The BIOS did not confirm the last power-ons"],
            ["Host flags", "0x00", "Settings change from the OS: not allowed"],
            ["Auto power-on", "0xFF (erased)", "Not armed"]])
        XCTAssertEqual(tables[0].rowInfo.count, 5)
        XCTAssertEqual(tables[0].rows[0][2].tone, .quiet)
        XCTAssertEqual(tables[1].rows.map { $0.map(\.text) }, [
            ["1.", "0xFC", "EC start after power reached the EC, or the second record of one start (probably)", ""],
            ["2.", "0x20", "The GPU stopped answering temperature reads in S0", "Processor 65 °C"]])
        XCTAssertEqual(tables[1].note, "2 of 32 records written")
        XCTAssertEqual(tables[1].infoColumn, 1)
        XCTAssertTrue(tables[1].rowInfo[1]?.help.text.contains("The EC resets itself.") == true)
    }

    func testOneArea() throws {
        let read = try runtime { $0[Layout.bootRetries] = 1 }
        let tables = UEFIECRuntimeTables.tables(read, started: true, only: .bootRetries, in: .english)
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables[0].rows.map { $0[0].text }, ["Boot retry counter"])
        XCTAssertNotNil(tables[0].rowInfo[0])
    }

    /// NM-D711: its own codes, the pair as one event, the boot watchdog
    /// instead of the counter.
    func testNMD711() throws {
        let read = try runtime(firmware: ECEventTable.legionNMD711) { bytes in
            bytes[Layout.eventLog...(Layout.eventLog + 7)] = [0, 0x66, 0, 0, 4, 0x01, 0, 0][...]
            bytes[Layout.bootWatchdog] = 0x01
        }
        let tables = UEFIECRuntimeTables.tables(read, started: nil, in: .english)
        XCTAssertEqual(tables[0].rows.map { $0[0].text }, ["Board", "Host flags", "Boot watchdog", "Auto power-on"])
        XCTAssertEqual(tables[0].rows[2].map(\.text), ["Boot watchdog", "0x01", "Armed by the host"])
        XCTAssertEqual(tables[1].rows.map { $0[1].text }, ["0x66 + 0x01"])
        XCTAssertEqual(tables[1].note, "2 of 28 records written")
        let watchdog = UEFIECRuntimeTables.tables(read, started: nil, only: .bootWatchdog, in: .english)
        XCTAssertEqual(watchdog.map { $0.rows.count }, [1])
    }
}
