import ECImage
@testable import ECRuntimeData
import Foundation
import LocalizedText
import XCTest

/// The settings ring of the ENE KB9542 firmware FDQ51, on made reads and on
/// the ones of the folder `EC_CHIP_READS`.
final class ENESettingsTests: XCTestCase {
    typealias Layout = ENESettings.Layout

    /// The record of the LA-J521P whose rail protection tripped.
    static let tripped: [UInt8] = [0x5A, 0xA5, 0, 0, 0x01, 0x1B, 0, 0, 0x04, 0, 0, 0, 0x10, 0x41, 0x03, 0x01,
                                   0x02, 0, 0x01, 0, 0, 0x10, 0, 0x02, 0x41, 0x01, 0x01, 0, 0, 0]

    func settings(fill: UInt8 = 0, known: Bool = true, _ records: [Int: [UInt8]] = [:]) -> ENESettings {
        var data = Data(repeating: 0xFF, count: Layout.chipSize)
        data.replaceSubrange(Layout.recordsRange, with: Data(repeating: fill, count: Layout.recordsRange.count))
        for (slot, record) in records {
            let at = Layout.records + slot * Layout.slotSize
            data.replaceSubrange(at..<(at + Layout.slotSize),
                                 with: record + [UInt8](repeating: 0, count: Layout.slotSize - record.count))
        }
        return ENESettings(chipRead: data, isKnownBuild: known)
    }

    func rows(_ settings: ENESettings) -> [String: [String]] {
        let report = ECRuntimeReport(settings, in: .english)
        return Dictionary(uniqueKeysWithValues: report.values.map { ($0.name, [$0.contents, $0.meaning]) })
    }

    func testTheRecordInForce() throws {
        let read = settings([8: Self.tripped])
        XCTAssertEqual(read.candidates.map(\.slot), [8])
        XCTAssertEqual(read.slots.filter { $0 == .cleared }.count, 15)
        XCTAssertEqual(read.record?.slot, 8)
        XCTAssertTrue(try XCTUnwrap(read.record).railTripAndLatch)
        let rows = rows(read)
        XCTAssertEqual(rows["Settings records"], ["Slot 8 at 0x27400", "The record in force"])
        XCTAssertEqual(rows["Last power-on"], ["0x01", "Power button"])
        XCTAssertEqual(rows["Last forced shutdown"], ["0x1B", "Rail protection tripped"])
        XCTAssertEqual(rows["Byte stored with the shutdown"], ["0x00", "Not written with this shutdown reason; left from an earlier shutdown"])
        XCTAssertEqual(rows["Reset cause"], ["0x04", "Meaning not decoded"])
        XCTAssertEqual(rows["Input latch"], ["0x01", "Set: the EC refuses to power on"])
        XCTAssertNotNil(ECRuntimeReport(read, in: .english).note)
    }

    /// A review's rows stand in the window the code sees the page through,
    /// at the first slot.
    func testAValueNamesItsReviewRowAndItsOwnAddress() throws {
        let report = ECRuntimeReport(settings([8: Self.tripped]), in: .english)
        let shutdown = try XCTUnwrap(report.values.first { $0.name == "Last forced shutdown" })
        XCTAssertEqual(shutdown.address, 0x27405)
        XCTAssertEqual(shutdown.row, 0x3005)
        XCTAssertEqual(report.values.first { $0.kind == .settingsRecords }?.row, 0x3000)
        XCTAssertEqual(report.values.first { $0.kind == .hostData }?.row, 0x3800)
        XCTAssertNil(report.eventLog)
    }

    func testClearedAndErasedAreTwoStates() {
        XCTAssertEqual(rows(settings(fill: 0x00))["Settings records"],
                       ["No valid record", "The EC starts with its defaults"])
        let erased = settings(fill: 0xFF)
        XCTAssertEqual(rows(erased)["Settings records"],
                       ["No valid record (erased)", "Erased, and not written by the EC since: the EC starts with its defaults"])
        XCTAssertEqual(erased.areas.map(\.erased), [true, true])
        XCTAssertNil(rows(erased)["Input latch"])
    }

    /// The EC takes none of several: their bytes are shown, and nothing of
    /// them is read.
    func testMoreThanOneValidSlot() {
        let read = settings([3: Self.tripped, 4: Self.tripped])
        XCTAssertNil(read.record)
        XCTAssertEqual(rows(read)["Settings records"],
                       ["Slots 3, 4", "More than one valid record: the EC ignores them and starts with its defaults"])
        let ring = ECRuntimeReport(read, in: .english).values.first { $0.kind == .settingsRecords }
        XCTAssertEqual(ring?.explanation.filter { $0.contains("5A A5 00 00 01 1B") }.count, 2)
        XCTAssertNil(rows(read)["Last power-on"])
        XCTAssertNil(ECRuntimeReport(read, in: .english).note)
    }

    func testWrittenBytesWithoutTheHeader() {
        XCTAssertEqual(settings([5: [0x5A, 0x00, 0x01]]).slots[5], .other)
    }

    func testReasonsNoReviewExplainsAndTheCountdownBit() throws {
        var record = Self.tripped
        record[Layout.powerOnReason] = 0x33
        record[Layout.shutdownReason] = 0x8A
        record[Layout.shutdownByte] = 0x46
        record[Layout.inputLatch] = 7
        let read = settings([0: record])
        let rows = rows(read)
        XCTAssertEqual(rows["Last power-on"], ["0x33", "Meaning not decoded"])
        XCTAssertEqual(rows["Last forced shutdown"], ["0x8A", "Battery too hot"])
        XCTAssertTrue(try XCTUnwrap(read.record).restartCountdownRan)
        XCTAssertEqual(rows["Byte stored with the shutdown"], ["0x46", "Not written with this shutdown reason; left from an earlier shutdown"], "none with bit 7")
        record[Layout.shutdownReason] = 0x0A
        XCTAssertEqual(self.rows(settings([0: record]))["Byte stored with the shutdown"], ["0x46", "EC RAM byte stored with this shutdown reason"])
        XCTAssertEqual(rows["Input latch"], ["0x07", "A value the firmware never writes"])
    }

    func testAnUnknownBuildsMeaningsAreProbable() {
        let rows = rows(settings(known: false, [8: Self.tripped]))
        XCTAssertEqual(rows["Board"]?.last, "An unknown build, told by its project name")
        XCTAssertEqual(rows["Last forced shutdown"]?.last, "Rail protection tripped (probably)")
        XCTAssertNil(ECRuntimeReport(settings(known: false, [8: Self.tripped]), in: .english).note)
    }

    /// The computer's own data is named, and nothing of it is in the words.
    func testTheHostDataIsNotShown() {
        var data = Data(repeating: 0x00, count: Layout.chipSize)
        data.replaceSubrange(Layout.hostData, with: Data(repeating: 0x51, count: Layout.hostData.count))
        let report = ECRuntimeReport(ENESettings(chipRead: data, isKnownBuild: true), in: .english)
        XCTAssertEqual(report.values.first { $0.kind == .hostData }?.contents, "8 × 256 bytes")
        for value in report.values {
            let words = ([value.contents, value.meaning] + value.explanation).joined()
            XCTAssertFalse(words.contains("51 51") || words.contains("QQ"), value.name)
        }
    }

    // MARK: - The reads at hand

    func real(_ name: String) throws -> (Data, ECFirmware) {
        guard let folder = ProcessInfo.processInfo.environment["EC_CHIP_READS"],
              let data = try? Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(name))
        else { throw XCTSkip("no \(name) in EC_CHIP_READS") }
        return (data, try ECFirmware(slice: data))
    }

    func testTheReadOfTheTrippedBoard() throws {
        let (data, firmware) = try real("ENE_KB9542_160KB_CRC32_0x8EE06EAC-alienwaredump.bin")
        let read = try XCTUnwrap(ENESettings(slice: data, firmware: firmware))
        XCTAssertTrue(read.isKnownBuild)
        XCTAssertEqual(read.candidates.map(\.slot), [8])
        XCTAssertEqual(read.slots.filter { $0 == .cleared }.count, 15)
        XCTAssertEqual(read.record?.raw.prefix(Layout.recordSize).map { $0 }, Self.tripped)
        guard case .ene? = ECChipData.read(slice: data + Data(repeating: 0x5A, count: 0x100), module: firmware.sha256)
        else { return XCTFail("a dump going on") }
        XCTAssertNil(ECChipData.read(slice: data, module: String(repeating: "0", count: 64)), "another module")
        XCTAssertNil(ENESettings(slice: data.prefix(0x27800), firmware: firmware), "cut short")
        XCTAssertEqual(ENESettings(slice: (Data([0]) + data).dropFirst(), firmware: firmware), read, "a slice from inside a dump")
    }

    func testTheErasedRead() throws {
        let (data, firmware) = try real("EC_ENE.bin")
        let read = try XCTUnwrap(ENESettings(slice: data, firmware: firmware))
        XCTAssertTrue(read.isKnownBuild)
        XCTAssertTrue(read.slots.allSatisfy { $0 == .erased })
    }

    /// The same chip on another board keeps a ring no review has read.
    func testAnotherProjectIsNotRead() throws {
        let (data, firmware) = try real("KB9540_160KB_CRC32_0x70EEE0F9.orig.bin")
        XCTAssertNil(ECChipData(slice: data, firmware: firmware))
    }
}
