@testable import CodeAnalysis
import Localization
@testable import UEFITool
import UEFIImage
import XCTest

/// The run-time data rows say only what the review says: a short meaning on
/// the row, the review's full words behind its (i).
final class UEFIECRuntimeDetailTests: XCTestCase {
    private func field(_ name: String, _ type: String, _ value: UInt64, comment: String? = nil,
                       member: String? = nil, memberComment: String? = nil, isEnum: Bool = false)
        -> ECFlashDataDecoder.Field {
        .init(name: name, type: type, value: value, bits: nil, comment: comment, member: member,
              memberComment: memberComment, isEnum: isEnum, display: nil)
    }

    func testALogIsARowPerWrittenRecordWithTheEventBehindItsInfo() {
        let used = ECFlashDataDecoder.Element(index: 0, offset: 0x2B800, raw: [0, 0xFC, 0x2D, 0], free: false, fields: [
            field("SlotOffset", "UINT8", 0),
            field("EventCode", "EC_EVENT_CODE", 0xFC, comment: "what happened", member: "EvtPowerOn",
                  memberComment: "Logged at power-on. The EC lost its supply.", isEnum: true),
            field("TempCpu", "UINT8", 0x2D, comment: "CPU temperature")])
        var unknown = used
        unknown.index = 1
        unknown.fields[1].value = 0x77
        unknown.fields[1].member = nil
        unknown.fields[1].memberComment = nil
        var free = used
        free.index = 2
        free.free = true
        let area = ECFlashDataDecoder.Area(address: 0x2B800, size: 12, label: nil, format: "R[3]", meaning: nil,
                                           note: nil, confidence: "established", writers: ["0x144B0"], readers: [],
                                           elements: [used, unknown, free], problem: nil, erased: false)
        let log = UEFIECRuntimeDetail.tables(.decoded([area]), image: NodeID([0, 1]), in: .english)[0]
        XCTAssertEqual(log.columns, ["#", "Event", "Meaning", "Data"])
        XCTAssertEqual(log.rows.map { $0.map(\.text) }, [
            ["1.", "EvtPowerOn (0xFC)", "Logged at power-on", "TempCpu 0x2D"],
            ["2.", "0x77", "not in the review", "TempCpu 0x2D"]], "free slots are not listed")
        XCTAssertTrue(log.rows[0][1].isStrong)
        XCTAssertEqual(log.rows[0][2].tone, .quiet)
        XCTAssertEqual(log.infoColumn, 1)
        let info = log.rowInfo[0]?.help.text ?? ""
        XCTAssertTrue(info.contains("Logged at power-on. The EC lost its supply."), info)
        XCTAssertTrue(info.contains("TempCpu 0x2D: CPU temperature"), info)
        XCTAssertTrue(info.contains("Bytes: 00 FC 2D 00"), info)
        XCTAssertEqual(log.rowInfo[0]?.links,
                       [.init("Writes 0x144B0", target: .code(image: NodeID([0, 1]), address: 0x144B0))])
        XCTAssertTrue(log.note?.hasPrefix("2 of 3 records written") == true)
    }

    func testAValueIsARowWithItsMeaningAndTheReviewBehindItsInfo() {
        let element = ECFlashDataDecoder.Element(index: nil, offset: 0x2A600, raw: [3], free: false, fields: [
            field("EC_BOOT_RETRY_COUNT", "EC_BOOT_RETRY_COUNT", 3, member: "BootRetry3",
                  memberComment: "Reset three times in a row; the limit.", isEnum: true)])
        let area = ECFlashDataDecoder.Area(address: 0x2A600, size: 1, label: nil, format: "EC_BOOT_RETRY_COUNT",
                                           meaning: "Self-reset count", note: nil, confidence: nil, writers: [],
                                           readers: [], elements: [element], problem: nil, erased: false)
        let values = UEFIECRuntimeDetail.tables(.decoded([area]), in: .english)[0]
        XCTAssertEqual(values.rows.map { $0.map(\.text) },
                       [["0x2A600 EC_BOOT_RETRY_COUNT", "0x03 BootRetry3", "Reset three times in a row"]])
        XCTAssertEqual(values.infoColumn, 0)
        XCTAssertTrue(values.rowInfo[0]?.help.text.contains("Self-reset count") == true)
    }

    func testAnUnnamedFieldIsShownAsUnknown() {
        let element = ECFlashDataDecoder.Element(index: nil, offset: 0x2A800, raw: [0], free: false, fields: [
            .init(name: "Unused0", type: "uchar", value: 0, bits: 1, comment: nil, member: nil,
                  memberComment: nil, isEnum: false, display: nil),
            .init(name: "OneShot", type: "uchar", value: 1, bits: 1, comment: "Set once.", member: nil,
                  memberComment: nil, isEnum: false, display: nil)])
        let area = ECFlashDataDecoder.Area(address: 0x2A800, size: 1, label: nil, format: "F", meaning: nil,
                                           note: nil, confidence: nil, writers: [], readers: [], elements: [element],
                                           problem: nil, erased: false)
        let values = UEFIECRuntimeDetail.tables(.decoded([area]), in: .english)[0]
        XCTAssertEqual(values.rows.map { $0[1].text + "|" + $0[2].text }, ["0x0|unknown", "0x1|Set once"])
    }

    func testATemperatureIsShownAsTheReviewsDisplaySays() {
        var hot = field("TempCpu", "UINT8", 0x41)
        hot.display = FieldDisplay(kind: .number, unit: "°C", none: [0])
        var none = hot
        none.value = 0
        let record = ECFlashDataDecoder.Element(index: 0, offset: 0, raw: [0, 1, 0x41, 0], free: false, fields: [
            field("EventCode", "E", 1, member: "Evt", isEnum: true), hot])
        var empty = record
        empty.fields[1] = none
        let area = ECFlashDataDecoder.Area(address: 0, size: 8, label: nil, format: "R[2]", meaning: nil, note: nil,
                                           confidence: nil, writers: [], readers: [], elements: [record, empty],
                                           problem: nil, erased: false)
        let log = UEFIECRuntimeDetail.tables(.decoded([area]), in: .english)[0]
        XCTAssertEqual(log.rows.map { $0[3].text }, ["TempCpu 65 °C", ""], "no reading, no entry")
    }

    /// The panel's tables over a real chip read and the published review,
    /// when the environment names them (`EC_STORE_ROOT`, `EC_CHIP`).
    func testARealChipRead() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["EC_STORE_ROOT"], let chip = env["EC_CHIP"] else { throw XCTSkip("no store or chip read") }
        let store = try ContentStore(root: URL(fileURLWithPath: root), create: false)
        let module = try XCTUnwrap(SHA256Digest(hex: "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39"))
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let areas = ECFlashDataDecoder.decode(records: try store.moduleRecords(for: manifest),
                                              types: try store.reviewTypes(for: manifest) ?? [:],
                                              displays: try store.reviewDisplays(for: manifest) ?? [:],
                                              bytes: try Data(contentsOf: URL(fileURLWithPath: chip)))
        print("REV", manifest.reading?.rev ?? -1)
        for table in UEFIECRuntimeDetail.tables(.decoded(areas), in: .english) {
            print("TABLE", table.title)
            for row in table.rows.prefix(6) { print("ROW", row.map(\.text).joined(separator: " | ")) }
        }
    }

    func testNoReviewIsSaid() {
        let tables = UEFIECRuntimeDetail.tables(.noReview, in: .english)
        XCTAssertEqual(tables.count, 1)
        XCTAssertNotNil(tables[0].note)
    }
}
