import ECRuntimeData
import Foundation
import Localization
@testable import UEFITool
import UEFIImage
import XCTest

/// The run-time data as the built-in parser reads it: the values, the log,
/// and the review's links only where the store has a review.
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
        let link = UEFIDetailField.Link("Writes 0x71CE", target: .code(image: NodeID([0]), address: 0x71CE))
        let tables = UEFIECRuntimeTables.tables(read, started: true, only: .bootRetries,
                                                links: [Layout.bootRetries: [link]], in: .english)
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables[0].rows.map { $0[0].text }, ["Boot retry counter"])
        XCTAssertEqual(tables[0].rowInfo[0]?.links, [link])
    }

    func testAnotherFirmwaresCodesAreNumbers() throws {
        let read = try runtime(firmware: "4cd959a439cda27b076e895a83e2ba91df960889832c578f2dc1d358bf1eef37") { bytes in
            bytes[Layout.eventLog...(Layout.eventLog + 3)] = [0, 0x66, 0, 0][...]
        }
        let log = UEFIECRuntimeTables.tables(read, started: nil, only: .eventLog, in: .english)[0]
        XCTAssertEqual(log.rows[0].map(\.text), ["1.", "0x66", "unknown", ""])
        XCTAssertEqual(log.note, "1 of 32 records written. The event codes of this firmware are not known: they are shown as numbers.")
    }
}
