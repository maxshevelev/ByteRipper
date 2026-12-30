import ECImage
@testable import ECRuntimeData
import Foundation
import LocalizedText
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
        XCTAssertEqual(runtime.board, .legionNMD562)
        XCTAssertNil(runtime.bootWatchdogRaw)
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

    /// NM-D711: no boot-retry counter, 28 records and the overflow slot, the
    /// boot-watchdog flags past the log, codes of its own.
    func testANMD711Read() throws {
        let data = read { bytes in
            bytes[Layout.bootRetries] = 3
            log([[0x66, 0x30, 0x40], [0x01, 0, 0], [0xAA, 0, 0]], into: &bytes)
            bytes[Layout.bootWatchdog] = 0x03
        }
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: data, firmware: ECEventTable.legionNMD711))
        XCTAssertEqual(runtime.board, .legionNMD711)
        XCTAssertEqual(runtime.identification, .knownBuild)
        XCTAssertNil(runtime.bootRetriesRaw, "0x2A600 is not used there")
        XCTAssertTrue(runtime.bootWatchdogArmed)
        XCTAssertTrue(runtime.topSwapRequested)
        XCTAssertEqual(runtime.events[0].meaning?.action, .toS5)
        XCTAssertEqual(runtime.events[2].meaning?.action, .resetThenPowerOnWithTopSwap, "not NM-D562's 0xAA")
        XCTAssertEqual(runtime.areas.map(\.kind), [.unknown, .hostFlags, .eventLog, .bootWatchdog, .autoPowerOn],
                       "a written 0x2A600 is data no area explains")
        XCTAssertEqual(runtime.board.logRecords, 28)

        // The last record's GPU byte FF sends the next to the overflow slot.
        let overflow = try XCTUnwrap(ECRuntimeData(chipRead: read { bytes in
            log(Array(repeating: [0x01, 0, 0], count: 27) + [[0x11, 0x64, 0xFF]], into: &bytes)
            let at = Layout.overflowSlot
            bytes[at] = 0x70; bytes[at + 1] = 0x12; bytes[at + 2] = 0x40; bytes[at + 3] = 0x62
        }, firmware: ECEventTable.legionNMD711))
        XCTAssertEqual(overflow.events.count, 29)
        XCTAssertTrue(try XCTUnwrap(overflow.events.last).isOverflow)
        XCTAssertTrue(overflow.eventLogOverflows)
        XCTAssertFalse(overflow.eventLogStopsRecording, "NM-D562's defect")
        XCTAssertNil(ECRuntimeData(chipRead: read { bytes in
            log([[0x01, 0, 0]], into: &bytes)
            bytes[Layout.overflowSlot] = 0x10
        }, firmware: ECEventTable.legionNMD711), "the overflow slot numbers itself 0x70")
    }

    /// A build no review has seen is read as NM-D711 when its code holds
    /// that board's log routine, its codes then only probable.
    func testAnUnknownBuildWithNMD711sLogRoutineIsReadAsNMD711() throws {
        let unknown = String(repeating: "1", count: 64)
        let data = read { bytes in
            bytes.replaceSubrange(0x11436..<(0x11436 + ECRuntimeData.nmD711LogPush.count),
                                  with: ECRuntimeData.nmD711LogPush)
            log([[0x66, 0, 0]], into: &bytes)
        }
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: data, firmware: unknown))
        XCTAssertEqual(runtime.board, .legionNMD711)
        XCTAssertEqual(runtime.identification, .logRoutine)
        XCTAssertFalse(runtime.knowsEventCodes)
        let report = ECRuntimeReport(runtime, started: nil, in: .english)
        XCTAssertTrue(report.events[0].meaning.hasSuffix("(probably)"), report.events[0].meaning)
        XCTAssertTrue(report.eventLogNote.contains("unknown build"), report.eventLogNote)
        XCTAssertEqual(report.values.first?.meaning, "An unknown build, told by its event log code")

        // A log NM-D711 could not have written belongs to another board.
        func withRoutine(_ edit: (inout [UInt8]) -> Void) -> Data {
            read { bytes in
                bytes.replaceSubrange(0x11436..<(0x11436 + ECRuntimeData.nmD711LogPush.count),
                                      with: ECRuntimeData.nmD711LogPush)
                edit(&bytes)
            }
        }
        XCTAssertNil(ECRuntimeData(chipRead: withRoutine { log([[0x01, 0, 0], [0xFC, 0, 0]], into: &$0) },
                                   firmware: unknown), "a start record")
        XCTAssertNil(ECRuntimeData(chipRead: withRoutine { bytes in
            log([[0x01, 0, 0]], into: &bytes)
            bytes[Layout.overflowSlot + 6] = 0
        }, firmware: unknown), "bytes between the overflow slot and the flags")
        XCTAssertNotNil(ECRuntimeData(chipRead: withRoutine { log([[0xFC, 0, 0]], into: &$0) },
                                      firmware: ECEventTable.legionNMD711), "a known build is not second-guessed")
    }

    /// NM-D711's 0x66 is always followed by 0x01 for the same power-off:
    /// one event.
    func testAPairIsOneEvent() throws {
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: read {
            log([[0x66, 0, 0], [0x01, 0, 0], [0x01, 0, 0]], into: &$0)
        }, firmware: ECEventTable.legionNMD711))
        let report = ECRuntimeReport(runtime, started: nil, in: .english)
        XCTAssertEqual(report.events.map(\.code), ["0x66 + 0x01", "0x01"])
        XCTAssertEqual(report.events.map(\.number), [1, 2])
        XCTAssertEqual(report.recordsWritten, 3)
        XCTAssertTrue(report.eventLogNote.hasPrefix("3 of 28"), report.eventLogNote)
        let d562 = ECRuntimeReport(try XCTUnwrap(ECRuntimeData(chipRead: read {
            log([[0x66, 0, 0], [0x01, 0, 0]], into: &$0)
        }, firmware: d562)), started: nil, in: .english)
        XCTAssertEqual(d562.events.map(\.code), ["0x66", "0x01"], "NM-D562 has no such pair")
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

    /// NM-D562's slot 28 is an ordinary record of its 32, not NM-D711's
    /// overflow slot: with 29 records and with a full log, none is in an
    /// overflow slot and every record counts.
    func testNMD562sSlot28IsAnOrdinaryRecord() throws {
        for count in [29, 32] {
            let records = Array(repeating: [UInt8]([0x01, 0x30, 0x40]), count: count)
            let runtime = try XCTUnwrap(ECRuntimeData(chipRead: read { log(records, into: &$0) }, firmware: d562))
            XCTAssertEqual(runtime.events.count, count)
            XCTAssertFalse(runtime.events.contains { $0.isOverflow }, "\(count) records")
            XCTAssertFalse(runtime.eventLogOverflows, "\(count) records")
            let report = ECRuntimeReport(runtime, started: nil, in: .english)
            XCTAssertEqual(report.recordsWritten, count)
            XCTAssertFalse(report.eventLogNote.contains("overflow"), report.eventLogNote)
        }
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
    func data(_ name: String) throws -> Data {
        guard let folder = ProcessInfo.processInfo.environment["EC_CHIP_READS"] else {
            throw XCTSkip("EC_CHIP_READS names no folder")
        }
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("no \(name)") }
        return data
    }

    func reading(_ name: String) throws -> (ECFirmware, ECRuntimeData?) {
        let data = try data(name)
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
        let runtime = try reading("ITE_I2C_822702_192KB_CRC32_0x4EB38A0A.orig.bin").1
        let read = try XCTUnwrap(runtime)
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

    /// The bytes of a dump from where the module starts in it, read only as a
    /// chip read of that very module.
    func testASliceIsReadOnlyAsAChipReadOfItsModule() throws {
        func retries(_ data: Data, _ module: String) -> Int? {
            guard case .ite(let runtime)? = ECChipData.read(slice: data, module: module) else { return nil }
            return runtime.bootRetries
        }
        guard let folder = ProcessInfo.processInfo.environment["EC_CHIP_READS"] else {
            throw XCTSkip("EC_CHIP_READS names no folder")
        }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("ITE_I2C_822702_192KB_CRC32_0x48A9B982.orig.bin")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("no read") }
        XCTAssertEqual(retries(data, ECEventTable.legionNMD562), 3)
        XCTAssertEqual(retries(data + Data(repeating: 0x5A, count: 0x100), ECEventTable.legionNMD562), 3, "a dump going on")
        XCTAssertNil(ECChipData.read(slice: data, module: String(repeating: "0", count: 64)), "another module")
        var copy = data
        copy.replaceSubrange(0x2A000..<0x30000, with: Data(repeating: 0xFF, count: 0x6000))
        XCTAssertNil(ECChipData.read(slice: copy, module: ECEventTable.legionNMD562), "a BIOS copy")
        // A copy inside a whole SPI dump: past its erased areas lies what
        // follows it in the SPI, not FF.
        copy.replaceSubrange(0x2C000..<0x30000, with: Data(repeating: 0x5A, count: 0x4000))
        XCTAssertNil(ECChipData.read(slice: copy, module: ECEventTable.legionNMD562), "a copy in an SPI dump")
    }

    /// Both NM-D711 builds are known, and both hold the log routine that
    /// tells an unknown build; NM-D562's does not.
    func testNMD711sTwoBuilds() throws {
        for name in ["ITE_I2C_822702_192KB.orig.bin", "ITE_I2C_822702_192KB.BAD.orig.bin"] {
            // Read first: a skip thrown inside XCTUnwrap counts as a failure.
            let runtime = try reading(name).1
            let read = try XCTUnwrap(runtime, name)
            XCTAssertEqual(read.board, .legionNMD711, name)
            XCTAssertTrue(read.knowsEventCodes)
            XCTAssertFalse(read.events.isEmpty)
            XCTAssertTrue(read.events.allSatisfy { $0.meaning != nil }, "\(name): \(read.events.map(\.code))")
            let bytes = try data(name)
            XCTAssertEqual(ECRuntimeData.board(of: [UInt8](bytes), firmware: "")?.0, .legionNMD711, name)
        }
        let d562 = try data("ITE_I2C_822702_192KB_CRC32_0x48A9B982.orig.bin")
        XCTAssertNil(ECRuntimeData.board(of: [UInt8](d562), firmware: ""), "no NM-D711 routine")
    }
}
