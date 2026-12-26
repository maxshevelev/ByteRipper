import LocalizedText
import ToolModuleCore
import UEFIImage
import XCTest
@testable import DescriptorTables

final class DescriptorAccessTablesTests: XCTestCase {
    private enum Nowhere: DetailTableTarget {
        case nowhere
        func followHint(in language: AppLanguage) -> String { "" }
    }

    /// A descriptor of CSME 12 with its master words at 0x80, each `word`.
    private func descriptor(masters word: UInt32) throws -> DescriptorInfo {
        var bytes = [UInt8](repeating: 0xFF, count: 0x1000)
        func put(_ value: UInt32, _ at: Int) {
            for i in 0..<4 { bytes[at + i] = UInt8(value >> (8 * UInt32(i)) & 0xFF) }
        }
        put(0x0FF0_A55A, 0x10)
        put(0x0004_0003, 0x14)
        put(0x5810_0008, 0x18)
        put(0x0034_0030, 0x1C)
        for i in 0..<5 { put(word, 0x80 + 4 * i) }
        return try XCTUnwrap(DescriptorInfo.read(at: 0, in: ImageReader(bytes)))
    }

    func testOpenRightsReadAsOpenForEveryRegion() throws {
        let open = try descriptor(masters: 0xFFFF_FFFF)
        let access: DetailTable<Nowhere> = try XCTUnwrap(DescriptorAccessTables.biosAccess(open, in: .english))
        XCTAssertTrue(access.rows.allSatisfy { $0[1].tone == .yes && $0[2].tone == .yes })
        let masters: DetailTable<Nowhere> = try XCTUnwrap(DescriptorAccessTables.masters(open, in: .english))
        XCTAssertEqual(masters.rows.map { $0[0].text }, ["BIOS", "ME", "GbE", "EC"])
        XCTAssertTrue(masters.rows.allSatisfy { $0[1].text == "0xFFF" && $0[2].text == "0xFFF" })
    }

    func testAMaskKeepsItsWidth() throws {
        let narrow = try descriptor(masters: 0x00A0_0F00)
        let masters: DetailTable<Nowhere> = try XCTUnwrap(DescriptorAccessTables.masters(narrow, in: .english))
        XCTAssertEqual(masters.rows[0].map(\.text), ["BIOS", "0x00F", "0x00A"])
    }
}
