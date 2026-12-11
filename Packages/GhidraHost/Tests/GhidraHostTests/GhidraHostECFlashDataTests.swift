import ECImage
import XCTest
@testable import GhidraHost

/// Where the `eflash_data` block of an EC module ends: what a host update
/// rewrites, and on a chip read the whole read, so a data area the code
/// points at past the host update's end (NM-E681's log at 0x3B800 of a
/// 256 KB read, its image reaching 0x2E95C) has a block to lie in.
final class GhidraHostECFlashDataTests: XCTestCase {
    private let family = ECChipFamily.iteNDS32

    func testABIOSCopyEndsWhereTheHostUpdateEnds() {
        XCTAssertEqual(GhidraHost.ecFlashDataEnd(family, sliceSize: 0x30000, chipRead: false), 0x2C000)
    }

    func testAChipReadReachesTheEndOfTheRead() {
        XCTAssertEqual(GhidraHost.ecFlashDataEnd(family, sliceSize: 0x40000, chipRead: true), 0x40000)
    }

    func testAChipReadSmallerThanTheHostUpdateKeepsTheHostUpdatesEnd() {
        XCTAssertEqual(GhidraHost.ecFlashDataEnd(family, sliceSize: 0x20000, chipRead: true), 0x2C000)
    }

    func testAFamilyWithNoHostUpdateHasNoAreaInACopy() {
        XCTAssertNil(GhidraHost.ecFlashDataEnd(.ite8051, sliceSize: 0x20000, chipRead: false))
    }
}
