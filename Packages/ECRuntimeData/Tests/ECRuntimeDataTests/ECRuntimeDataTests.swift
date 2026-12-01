import ECImage
@testable import ECRuntimeData
import Foundation
import Localization
import XCTest

final class ECRuntimeDataTests: XCTestCase {
    typealias Layout = ECRuntimeData.Layout
    let d562 = ECEventTable.legionNMD562

    /// A chip read with every area erased, then `edit`ed.
    func read(_ edit: (inout [UInt8]) -> Void) -> Data {
        var bytes = [UInt8](repeating: 0xFF, count: Layout.chipSize)
        edit(&bytes)
        return Data(bytes)
    }

    func log(_ records: [[UInt8]], into bytes: inout [UInt8]) {
        for (slot, record) in records.enumerated() {
            let at = Layout.eventLog + slot * 4
            bytes[at] = UInt8(slot * 4)
            for (index, byte) in record.enumerated() { bytes[at + 1 + index] = byte }
        }
    }

    func testTheValuesAndTheLogOfARead() throws {
        let data = read { bytes in
            bytes[Layout.bootRetries] = 3
            bytes[Layout.hostFlags] = 0
            log([[0xFC, 0, 0], [0x20, 0x41, 0x00], [0x77, 0x30, 0x40]], into: &bytes)
        }
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: data, firmware: d562))
        XCTAssertEqual(runtime.bootRetries, 3)
        XCTAssertFalse(runtime.settingsChangeTokenPending)
        XCTAssertFalse(runtime.autoPowerOnArmed, "erased: not armed")
        XCTAssertEqual(runtime.events.map(\.code), [0xFC, 0x20, 0x77])
        XCTAssertNil(runtime.events[0].processorTemperature, "0 is no reading")
        XCTAssertEqual(runtime.events[1].processorTemperature, 0x41)
        XCTAssertNil(runtime.events[1].gpuTemperature)
        XCTAssertEqual(runtime.events[1].meaning?.action, .reset)
        XCTAssertNil(runtime.events[2].meaning, "a code the firmware never logs")
        XCTAssertTrue(runtime.knowsEventCodes)
        XCTAssertEqual(runtime.areas.map(\.kind), [.bootRetries, .hostFlags, .eventLog, .autoPowerOn])
        XCTAssertEqual(runtime.areas.map(\.erased), [false, false, false, true])
        XCTAssertEqual(runtime.start, Layout.bootRetries)
    }

    func testAnErasedValueReadsAsTheFirmwareReadsIt() throws {
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: read { log([[0x01, 0, 0]], into: &$0) }, firmware: d562))
        XCTAssertEqual(runtime.bootRetries, 0)
        XCTAssertTrue(runtime.settingsChangeTokenPending, "FF has bit 1 set")
        let armed = try XCTUnwrap(ECRuntimeData(chipRead: read { $0[Layout.autoPowerOn] = 0x7F }, firmware: d562))
        XCTAssertTrue(armed.autoPowerOnArmed)
        XCTAssertEqual(ECRuntimeData(chipRead: read { $0[Layout.bootRetries] = 9 }, firmware: d562)?.bootRetries,
                       .some(nil), "a value the firmware never writes")
    }

    func testAFirmwareWithUnknownCodesKeepsThemAsNumbers() throws {
        let nmD711 = "4cd959a439cda27b076e895a83e2ba91df960889832c578f2dc1d358bf1eef37"
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: read { log([[0x66, 0, 0]], into: &$0) }, firmware: nmD711))
        XCTAssertFalse(runtime.knowsEventCodes)
        XCTAssertNil(runtime.events[0].meaning)
    }

    /// A firmware nobody checked may keep other things at these addresses.
    func testAnotherFirmwareIsNotRead() {
        XCTAssertNil(ECRuntimeData(chipRead: read { log([[0x01, 0, 0]], into: &$0) },
                                   firmware: String(repeating: "0", count: 64)))
    }

    func testAFullLogWhoseLastGPUByteIsErasedStopsRecording() throws {
        let records = Array(repeating: [UInt8]([0x01, 0x30, 0x40]), count: 31) + [[0x01, 0x30, 0xFF]]
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: read { log(records, into: &$0) }, firmware: d562))
        XCTAssertEqual(runtime.events.count, 32)
        XCTAssertTrue(runtime.eventLogStopsRecording)
        let fine = try XCTUnwrap(ECRuntimeData(chipRead: read { log(Array(records.prefix(31)), into: &$0) },
                                               firmware: d562))
        XCTAssertFalse(fine.eventLogStopsRecording)
    }

    /// Values read off bytes of another layout would be wrong: none are given.
    func testWhatIsNotThisLayoutIsNotRead() {
        XCTAssertNil(ECRuntimeData(chipRead: read { _ in }, firmware: d562), "all erased: a BIOS copy")
        XCTAssertNil(ECRuntimeData(chipRead: Data(repeating: 0xFF, count: 0x20000), firmware: d562))
        XCTAssertNil(ECRuntimeData(chipRead: read { $0[Layout.eventLog] = 0x10 }, firmware: d562),
                     "slot 0 must say 0")
        XCTAssertNil(ECRuntimeData(chipRead: read { bytes in
            log([[1, 0, 0], [1, 0, 0]], into: &bytes)
            bytes[Layout.eventLog + 4] = 0xFF
            bytes[Layout.eventLog + 8] = 8
            bytes[Layout.eventLog + 9] = 1
        }, firmware: d562), "a record after a free slot")
    }

    func testWrittenBytesOutsideTheAreasAreUnknownData() throws {
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: read { bytes in
            log([[1, 0, 0]], into: &bytes)
            bytes[0x2A100] = 0x12
            bytes[0x2A104] = 0x34
            bytes[0x2B000] = 0
        }, firmware: d562))
        let unknown = runtime.areas.filter { $0.kind == .unknown }.map(\.range)
        XCTAssertEqual(unknown, [0x2A100..<0x2A105, 0x2B000..<0x2B001])
        XCTAssertEqual(runtime.start, 0x2A000, "from the sector of the first written byte")
    }

    func testTheStartedByte() {
        XCTAssertEqual(ECRuntimeData.hasStarted(image: read { $0[0x8D] = 0 }), true)
        XCTAssertEqual(ECRuntimeData.hasStarted(image: read { $0[0x8D] = 0xAF }), false)
        XCTAssertNil(ECRuntimeData.hasStarted(image: read { _ in }))
    }
}

/// The chip reads at hand, from the folder `EC_CHIP_READS` names: the five
/// Legion reads, NM-D562 twice, NM-D563, NM-D711 twice.
final class ECRuntimeDataRealReadTests: XCTestCase {
    func reading(_ name: String) throws -> (ECFirmware, ECRuntimeData?) {
        guard let folder = ProcessInfo.processInfo.environment["EC_CHIP_READS"] else {
            throw XCTSkip("EC_CHIP_READS names no folder")
        }
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("no \(name)") }
        let firmware = try ECFirmware(slice: data)
        return (firmware, ECRuntimeData(chipRead: data, firmware: firmware.sha256))
    }

    func testNMD562WithThreeBootRetries() throws {
        let (firmware, runtime) = try reading("ITE_I2C_822702_192KB_CRC32_0x48A9B982.orig.bin")
        let read = try XCTUnwrap(runtime)
        XCTAssertEqual(firmware.sha256, ECEventTable.legionNMD562)
        XCTAssertEqual(read.bootRetries, 3)
        XCTAssertFalse(read.settingsChangeTokenPending)
        XCTAssertFalse(read.autoPowerOnArmed)
        XCTAssertTrue(read.knowsEventCodes)
        XCTAssertTrue(read.events.allSatisfy { $0.meaning != nil }, "\(read.events.map(\.code))")
        XCTAssertEqual(read.events.prefix(3).map(\.code), [0xFC, 0xFF, 0xFC])
        XCTAssertFalse(read.areas.contains { $0.kind == .unknown })
    }

    func testNMD562WithAFullLog() throws {
        let read = try XCTUnwrap(try reading("ITE_I2C_822702_192KB_CRC32_0x4EB38A0A.orig.bin").1)
        XCTAssertEqual(read.bootRetries, 0)
        XCTAssertEqual(read.events.first?.code, 0xFD)
        XCTAssertFalse(read.areas.contains { $0.kind == .unknown })
    }

    func testNMD563RunsTheSameFirmware() throws {
        let (firmware, runtime) = try reading("ITE_I2C_822702_192KB_CRC32_0xD5498830.orig.bin")
        XCTAssertEqual(firmware.sha256, ECEventTable.legionNMD562)
        let read = try XCTUnwrap(runtime)
        XCTAssertEqual(read.events[1].processorTemperature, 0x41)
        XCTAssertEqual(read.events[1].code, 0x20)
    }

    /// What a Code panel reads: the bytes from where the module starts in its
    /// dump, read only as a chip read of that very module.
    func testASliceIsReadOnlyAsAChipReadOfItsModule() throws {
        guard let folder = ProcessInfo.processInfo.environment["EC_CHIP_READS"] else {
            throw XCTSkip("EC_CHIP_READS names no folder")
        }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("ITE_I2C_822702_192KB_CRC32_0x48A9B982.orig.bin")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("no read") }
        XCTAssertEqual(ECRuntimeData.read(slice: data, module: ECEventTable.legionNMD562)?.bootRetries, 3)
        XCTAssertEqual(ECRuntimeData.read(slice: data + Data(repeating: 0x5A, count: 0x100),
                                          module: ECEventTable.legionNMD562)?.bootRetries, 3, "a dump going on")
        XCTAssertNil(ECRuntimeData.read(slice: data, module: String(repeating: "0", count: 64)), "another module")
        var copy = data
        copy.replaceSubrange(0x2A000..<0x30000, with: Data(repeating: 0xFF, count: 0x6000))
        XCTAssertNil(ECRuntimeData.read(slice: copy, module: ECEventTable.legionNMD562), "a BIOS copy")
        // A copy inside a whole SPI dump: past its erased areas lies what
        // follows it in the SPI, not FF.
        copy.replaceSubrange(0x2C000..<0x30000, with: Data(repeating: 0x5A, count: 0x4000))
        XCTAssertNil(ECRuntimeData.read(slice: copy, module: ECEventTable.legionNMD562), "a copy in an SPI dump")
    }

    func testNMD711KeepsItsCodesAsNumbers() throws {
        for name in ["ITE_I2C_822702_192KB.orig.bin", "ITE_I2C_822702_192KB.BAD.orig.bin"] {
            let read = try XCTUnwrap(try reading(name).1, name)
            XCTAssertFalse(read.knowsEventCodes)
            XCTAssertFalse(read.events.isEmpty)
        }
    }
}
