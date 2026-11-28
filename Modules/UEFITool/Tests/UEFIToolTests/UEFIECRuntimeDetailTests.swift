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
              memberComment: memberComment, isEnum: isEnum)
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
        let rows = UEFIECRuntimeDetail.fields(.decoded([area]), in: .english)
        XCTAssertEqual(rows.map(\.label), ["0x2B800 R[3]", "Record 0", "Record 1"], "free slots are not listed")
        XCTAssertEqual(rows[0].value, "2 of 3 records written")
        XCTAssertEqual(rows[1].value, "0xFC EvtPowerOn — Logged at power-on · TempCpu 0x2D")
        XCTAssertEqual(rows[2].value, "0x77 — not in the review · TempCpu 0x2D")
        let info = rows[1].help?.text ?? ""
        XCTAssertTrue(info.contains("EvtPowerOn (0xFC): Logged at power-on. The EC lost its supply."), info)
        XCTAssertTrue(info.contains("TempCpu 0x2D: CPU temperature"), info)
        XCTAssertTrue(info.contains("Bytes: 00 FC 2D 00"), info)
        XCTAssertTrue(rows[0].help?.text.contains("EventCode: what happened") == true)

        let linked = UEFIECRuntimeDetail.fields(.decoded([area]), image: NodeID([0, 1]), in: .english)
        XCTAssertEqual(linked[1].links, [.init("Writes 0x144B0", target: .code(image: NodeID([0, 1]), address: 0x144B0))])
    }

    func testAValueIsARowWithItsMeaningAndTheReviewBehindItsInfo() {
        let element = ECFlashDataDecoder.Element(index: nil, offset: 0x2A600, raw: [3], free: false, fields: [
            field("EC_BOOT_RETRY_COUNT", "EC_BOOT_RETRY_COUNT", 3, member: "BootRetry3",
                  memberComment: "Reset three times in a row; the limit.", isEnum: true)])
        let area = ECFlashDataDecoder.Area(address: 0x2A600, size: 1, label: nil, format: "EC_BOOT_RETRY_COUNT",
                                           meaning: "Self-reset count", note: nil, confidence: nil, writers: [],
                                           readers: [], elements: [element], problem: nil, erased: false)
        let rows = UEFIECRuntimeDetail.fields(.decoded([area]), in: .english)
        XCTAssertEqual(rows.map(\.label), ["0x2A600 EC_BOOT_RETRY_COUNT"])
        XCTAssertEqual(rows[0].value, "0x03 BootRetry3 — Reset three times in a row")
        XCTAssertTrue(rows[0].help?.text.contains("Self-reset count") == true)
    }

    func testAnUnnamedFieldIsShownAsUnknown() {
        let element = ECFlashDataDecoder.Element(index: nil, offset: 0x2A800, raw: [0], free: false, fields: [
            .init(name: "Unused0", type: "uchar", value: 0, bits: 1, comment: nil, member: nil,
                  memberComment: nil, isEnum: false),
            .init(name: "OneShot", type: "uchar", value: 1, bits: 1, comment: "Set once.", member: nil,
                  memberComment: nil, isEnum: false)])
        let area = ECFlashDataDecoder.Area(address: 0x2A800, size: 1, label: nil, format: "F", meaning: nil,
                                           note: nil, confidence: nil, writers: [], readers: [], elements: [element],
                                           problem: nil, erased: false)
        let rows = UEFIECRuntimeDetail.fields(.decoded([area]), in: .english)
        XCTAssertEqual(rows.map(\.value), ["0 — unknown", "1"])
    }

    func testNoReviewIsSaid() {
        let rows = UEFIECRuntimeDetail.fields(.noReview, in: .english)
        XCTAssertEqual(rows.count, 1)
    }
}
