import Foundation
import XCTest
@testable import ECImage

/// The family `ene-8051` (TOOL_CONTRACTS §18 W13), on images made here: no
/// firmware is needed.
final class ENEFirmwareTests: XCTestCase {
    /// An image of `size` bytes: code to 0x26ACD, erased after it.
    static func image(size: Int = 0x28000, name: String = "ABC12") -> Data {
        var data = Data(repeating: 0xFF, count: size)
        for at in 0..<min(size, 0x26ACD) { data[at] = UInt8(truncatingIfNeeded: at &* 7 | 1) }
        data.replaceSubrange(0..<3, with: [0x02, 0x0E, 0xE2])
        data.replaceSubrange(0x0F80..<0x0F90, with: [0xFF, 0xFF, 0, 0, 0x06, 0x20, 0x18, 0x02, 0x09] + Array("904x".utf8) + [0, 0, 0])
        data.replaceSubrange(0x4000..<0x4006, with: [0x1E, 0x18, 0x00, 0x41, 0x00, 0x0C])
        data.replaceSubrange(0x4006..<0x400E, with: Array(name.utf8) + [UInt8](repeating: 0, count: 8 - name.utf8.count))
        data[0x26ACC] = 0x22
        // Stubs less 2 and plus 2, 3, 7 and 8; a row to each but the last.
        for (at, change) in [(0x5000, -2), (0x5026, 2), (0x504B, 3), (0x50DF, 7), (0x5104, 8)] {
            data.replaceSubrange(at..<(at + stub(change).count), with: stub(change))
        }
        put(row(0x1234, 0x5000), at: 0x5200, in: &data)
        put(row(0x0010, 0x5026), at: 0x5205, in: &data)
        put(row(0x3FFF, 0x504B), at: 0x520A, in: &data)
        put(row(0x0100, 0x50DF), at: 0x520F, in: &data)
        // The code that computes a record's address: 0x27000 + 0x80 * n.
        put([0x75, 0xF0, 0x80, 0xA4, 0xFF, 0xE4, 0x2F, 0xFF, 0xE5, 0xF0, 0x34, 0x70, 0xFE, 0xE4, 0x34, 0x02, 0xFD],
            at: 0x16E6E, in: &data)
        // The interrupts: every vector but 5, 6 and 7, 0 and 2 to one handler.
        for number in 0..<32 { put([0x02, 0x90, UInt8(number == 2 ? 0 : number)], at: 0x8003 + 8 * number, in: &data) }
        for number in 5...7 { data[0x8003 + 8 * number] = 0x22 }
        return data
    }

    static func put(_ bytes: [UInt8], at: Int, in data: inout Data) {
        data.replaceSubrange(at..<(at + bytes.count), with: bytes)
    }

    static func stub(_ change: Int) -> [UInt8] {
        [0xC0, 0x82, 0xC0, 0x83, 0x90, 0x10, 0x01, 0xE0, 0xD0, 0x83, 0xD0, 0x82, 0xC0, 0xE0, 0x74, 0xA9, 0xC0, 0xE0,
         0x74, 0xFD, 0xC0, 0xE0, 0xC0, 0x82, 0xC0, 0x83, 0x90, 0x10, 0x05, 0xE0]
            + (change < 0 ? [0xC3, 0x94, UInt8(-change)] : [0x24, UInt8(change)]) + [0x90, 0x10, 0x01, 0xF0, 0x22]
    }

    /// `MOV DPTR,#target; AJMP stub`, for a row in the stub's 2 KB.
    static func row(_ target: Int, _ stub: Int) -> [UInt8] {
        [0x90, UInt8(target >> 8), UInt8(target & 0xFF), UInt8((stub >> 8 & 7) << 5 | 1), UInt8(stub & 0xFF)]
    }

    func testCallsAcrossPages() throws {
        let calls = try XCTUnwrap(try ECFirmware(slice: Self.image()).pageCalls)
        XCTAssertEqual(calls.stubs, [.init(at: 0x5000, page: 0, returnsTo: 0xFDA9), .init(at: 0x5026, page: 4, returnsTo: 0xFDA9),
                                     .init(at: 0x504B, page: 5, returnsTo: 0xFDA9), .init(at: 0x50DF, page: 9, returnsTo: 0xFDA9),
                                     .init(at: 0x5104, page: 10, returnsTo: 0xFDA9)])
        XCTAssertEqual(calls.rows, [.init(at: 0x5200, target: 0x1234), .init(at: 0x5205, target: 0x10010),
                                    .init(at: 0x520A, target: 0x17FFF), .init(at: 0x520F, target: 0x24100)])
        XCTAssertEqual(calls.rowsNotRead, [])
        XCTAssertEqual(calls.rowsPastImage, [])
    }

    func testARowThatCannotBeFollowedIsListed() throws {
        var data = Self.image()
        // Outside the window; a common page (less 1 is page 1); past the file;
        // in the erased space between the module's end and the run-time area.
        Self.put(Self.row(0x4000, 0x5026), at: 0x5214, in: &data)
        Self.put(Self.stub(-1), at: 0x5150, in: &data)
        Self.put(Self.row(0x0100, 0x5150), at: 0x5219, in: &data)
        Self.put(Self.row(0x0020, 0x5104), at: 0x521E, in: &data)
        Self.put(Self.row(0x2F00, 0x50DF), at: 0x5223, in: &data)
        let calls = try XCTUnwrap(try ECFirmware(slice: data).pageCalls)
        XCTAssertEqual(calls.rowsNotRead, [0x5214, 0x5219])
        XCTAssertEqual(calls.rowsPastImage, [.init(at: 0x521E, target: 0x28020), .init(at: 0x5223, target: 0x26F00)])
        XCTAssertEqual(calls.rows.count, 4)
    }

    func testVectors() throws {
        let calls = try XCTUnwrap(try ECFirmware(slice: Self.image()).pageCalls)
        XCTAssertEqual(calls.vectors.prefix(4), [.init(at: 0, target: 0x0EE2, name: "ResetEntry"),
                                                 .init(at: 0x8003, target: 0x9000, name: "Isr_Vector0"),
                                                 .init(at: 0x800B, target: 0x9001, name: "Isr_Vector1"),
                                                 .init(at: 0x8013, target: 0x9000, name: "Isr_Vector2")])
        XCTAssertEqual(calls.vectors.count, 30)
        XCTAssertEqual(calls.vectorsNotRead, [0x802B, 0x8033, 0x803B])
        // A file that ends among them: enough stand, the rest is listed.
        let cut = try XCTUnwrap(ECFirmware(slice: Self.image().prefix(0x80C0)).pageCalls)
        XCTAssertEqual(cut.vectorsNotRead, [0x802B, 0x8033, 0x803B] + (24..<32).map { 0x8003 + 8 * $0 })
        XCTAssertEqual(cut.rowsPastImage.count, 3)
    }

    func testTheRecordsAndWhatFollowsTheImage() throws {
        let plain = try ECFirmware(slice: Self.image())
        XCTAssertEqual(plain.family.runtimeAreaStart, 0x27000)
        XCTAssertTrue(plain.family.runtimeAreaIsRead)
        XCTAssertEqual(plain.family.slotEnd, 0x28000)

        // Code called where the records stand would be cut off.
        var cut = Self.image()
        Self.put(Self.row(0x3000, 0x50DF), at: 0x5214, in: &cut)
        XCTAssertThrowsError(try ECFirmware(slice: cut)) {
            XCTAssertEqual($0 as? ECFirmware.Failure, .codeInRuntimeArea(target: 0x27000, from: 0x5214))
        }
        // What follows the last page is no part of the module, and no chip read.
        var longer = Self.image(size: 0x30000)
        longer[0x28000] = 0
        longer[0x2FFFF] = 0
        let more = try ECFirmware(slice: longer)
        XCTAssertEqual(more.sha256, plain.sha256)
        XCTAssertFalse(more.chipRead)
        XCTAssertEqual(more.afterImage, .init(first: 0x28000, count: 2))
        XCTAssertEqual(more.parts.last, ECPart(kind: .free, range: 0x26AD0..<0x28000))
        longer[0x27000] = 0
        XCTAssertTrue(try ECFirmware(slice: longer).chipRead)
        XCTAssertEqual(try ECFirmware(slice: longer).parts.last, ECPart(kind: .runtimeData, range: 0x27000..<0x28000))
        XCTAssertNil(plain.afterImage)

        // The records one page past the last the code calls: that page is the image's too.
        var apart = Self.image(size: 0x40000)
        apart[0x16E6E + 11] = 0x90
        apart[0x29000] = 0x01
        let far = try ECFirmware(slice: apart)
        XCTAssertEqual(far.family.runtimeAreaStart, 0x29000)
        XCTAssertEqual(far.family.slotEnd, 0x2C000)
        XCTAssertEqual(far.extent, 0x26AD0)
        XCTAssertTrue(far.chipRead)

        // Without that code the pages' end is the limit, and nothing says it is read.
        var unknown = Self.image()
        unknown[0x16E6E] = 0
        unknown[0x27000] = 0x00
        let firmware = try ECFirmware(slice: unknown)
        XCTAssertFalse(firmware.family.runtimeAreaIsRead)
        XCTAssertEqual(firmware.extent, 0x27004)
        XCTAssertFalse(firmware.chipRead)
    }

    func testAnotherValueWhereTheFlagStandsIsTheImagesOwn() throws {
        let plain = try ECFirmware(slice: Self.image())
        var other = Self.image()
        other.replaceSubrange(0x0F80..<0x0F82, with: [0xAA, 0x12])
        let firmware = try ECFirmware(slice: other)
        var zeros = Self.image()
        zeros.replaceSubrange(0x0F80..<0x0F82, with: [0x00, 0x00])
        XCTAssertEqual(try ECFirmware(slice: zeros).sha256, plain.sha256)
        XCTAssertNotEqual(firmware.sha256, plain.sha256)
        XCTAssertEqual(firmware.masked, [.init(offset: 0x0F80, actual: 0xAA, normalised: 0xFF)])
        XCTAssertEqual([UInt8](firmware.image[0x0F80..<0x0F82]), [0xFF, 0x12])
    }

    func testWhatTellsTheFamily() {
        let data = Self.image()
        XCTAssertEqual(ECChipFamily.family(of: data)?.id, "ene-8051")
        // The reset vector; the build record's zero, century, month and day.
        for (at, byte) in [(0, 0x48), (0x0F82, 1), (0x0F85, 0x19), (0x0F87, 0x13), (0x0F88, 0x3A)] as [(Int, UInt8)] {
            var broken = data
            broken[at] = byte
            XCTAssertNil(ECChipFamily.family(of: broken), String(format: "0x%X", at))
        }
        // No stub; half the vectors, which is enough, and one fewer.
        var none = data
        for at in [0x5000, 0x5026, 0x504B, 0x50DF, 0x5104] { none[at] = 0 }
        XCTAssertNil(ECChipFamily.family(of: none))
        var half = data
        for number in 0..<13 where !(5...7).contains(number) { half[0x8003 + 8 * number + 8 * 8] = 0x22 }
        XCTAssertNotNil(ECChipFamily.family(of: half))
        for number in 0..<3 { half[0x8003 + 8 * number] = 0x22 }
        for number in 20..<32 { half[0x8003 + 8 * number] = 0x22 }
        XCTAssertNil(ECChipFamily.family(of: half))
        // An image that opens with a short jump over its maker's words.
        var haru = data
        haru.replaceSubrange(0..<16, with: [0x80, 0x0E, 0x12, 0x00, 0x20, 0x13, 0x11, 0x14] + Array("ENE Haru".utf8))
        XCTAssertNotNil(ECChipFamily.family(of: haru))
        // Cut short; a slice that does not begin at index 0; nothing.
        for size in [0, 1, 0x0F8F, 0x4000, 0x8003, 0x8010] { XCTAssertNil(ECChipFamily.family(of: data.prefix(size)), "\(size)") }
        XCTAssertEqual(ECChipFamily.family(of: (Data([1, 2, 3]) + data).dropFirst(3))?.id, "ene-8051")
    }

    func testTheNameAndTheSeries() throws {
        let firmware = try ECFirmware(slice: Self.image())
        XCTAssertEqual(firmware.buildRecord?.date, "2018-02-09")
        XCTAssertEqual(firmware.buildRecord?.series, "904x")
        XCTAssertEqual(firmware.moduleName, "ABC12-\(firmware.sha256.prefix(8))")
        // Other bytes where the name's mark stands: the series names it.
        var unnamed = Self.image()
        unnamed[0x4003] = 0x90
        let second = try ECFirmware(slice: unnamed)
        XCTAssertNil(second.version)
        XCTAssertEqual(second.moduleName, "ENE-904x-\(second.sha256.prefix(8))")
        unnamed.replaceSubrange(0x0F89..<0x0F8D, with: [0, 0, 0, 0])
        let third = try ECFirmware(slice: unnamed)
        XCTAssertNil(third.buildRecord?.series)
        XCTAssertEqual(third.moduleName, "EC-\(third.sha256.prefix(8))")
        XCTAssertNil(try ECFirmware(slice: Self.image(name: "ABC")).version, "three characters are no name")
    }

    /// The other window: 0x4000–0x7FFF, selected by 0x1003, page 1 the image's own.
    func testTheUpperWindow() throws {
        var data = Self.image()
        for (at, change) in [(0x5000, -2), (0x5026, 2), (0x504B, 3), (0x50DF, 7), (0x5104, 8)] {
            data.replaceSubrange(at..<(at + Self.stub(change).count), with: [UInt8](repeating: 0, count: Self.stub(change).count))
        }
        for (at, change) in [(0x1000, -1), (0x1026, 2)] {
            var stub = Self.stub(change)
            stub[6] = 0x03
            stub[stub.count - 3] = 0x03
            Self.put(stub, at: at, in: &data)
        }
        Self.put(Self.row(0x4100, 0x1000), at: 0x1200, in: &data)
        Self.put(Self.row(0x7FF0, 0x1026), at: 0x1205, in: &data)
        Self.put(Self.row(0x0100, 0x1026), at: 0x120A, in: &data)
        let firmware = try ECFirmware(slice: data)
        XCTAssertEqual(firmware.family.banking?.window, 0x4000..<0x8000)
        XCTAssertEqual(firmware.pageCalls?.stubs.map(\.page), [1, 4])
        XCTAssertEqual(firmware.pageCalls?.rows, [.init(at: 0x1200, target: 0x4100), .init(at: 0x1205, target: 0x13FF0)])
        XCTAssertEqual(firmware.pageCalls?.rowsNotRead, [0x120A])
        XCTAssertEqual(firmware.family.slotEnd, 0x14000, "the pages its code calls")
        XCTAssertEqual(firmware.extent, 0x14000)
    }

    func testWhatTheFirmwareWritesIsNoPartOfTheIdentity() throws {
        let data = Self.image()
        let firmware = try ECFirmware(slice: data)
        XCTAssertEqual(firmware.extent, 0x26AD0)
        XCTAssertFalse(firmware.chipRead)
        XCTAssertEqual(firmware.moduleName, "ABC12-\(firmware.sha256.prefix(8))")

        var read = data
        read.replaceSubrange(0x0F80..<0x0F82, with: [0xAA, 0xAA])
        read[0x27000] = 0x00
        read[0x27F10] = 0x04
        let chip = try ECFirmware(slice: read)
        XCTAssertEqual(chip.sha256, firmware.sha256)
        XCTAssertNotEqual(chip.rawSHA256, firmware.rawSHA256)
        XCTAssertTrue(chip.chipRead)
        XCTAssertEqual(chip.masked.map(\.actual), [0xAA, 0xAA])

        // Another version is another module; a byte in the last code page moves the extent.
        var newer = data
        newer[0x4001] = 0x17
        XCTAssertNotEqual(try ECFirmware(slice: newer).sha256, firmware.sha256)
        var longer = data
        longer[0x26FFF] = 0x22
        XCTAssertEqual(try ECFirmware(slice: longer).extent, 0x27000)
    }

    /// An image that claims more than `slotLimit` is none: by the page a stub
    /// selects, by where its records stand.
    func testAnImageThatClaimsTooMuchIsRefused() throws {
        for size in [0x28000, 0x100000] {
            var page = Self.image(size: size)
            page[0x16E6E] = 0       // no records: they would stand before page 15
            Self.put(Self.stub(13), at: 0x5104, in: &page)
            Self.put(Self.row(0x0100, 0x5104), at: 0x5214, in: &page)
            XCTAssertEqual(try ECFirmware(slice: page).family.slotEnd, ECPageCalls.slotLimit, "page 15 is the last")
            page[0x5104 + 31] = 14
            XCTAssertThrowsError(try ECFirmware(slice: page)) { XCTAssertEqual($0 as? ECFirmware.Failure, .notEC) }
            XCTAssertNil(ECFirmware.pagedImage(page))
            var records = Self.image(size: size)
            records[0x16E6E + 15] = 0x03
            records[0x16E6E + 11] = 0xFF
            XCTAssertEqual(try ECFirmware(slice: records).family.slotEnd, ECPageCalls.slotLimit)
            records[0x16E6E + 15] = 0x04
            records[0x16E6E + 11] = 0x00
            XCTAssertThrowsError(try ECFirmware(slice: records)) { XCTAssertEqual($0 as? ECFirmware.Failure, .notEC) }
        }
    }

    /// Rows that lead to each other, or to themselves, call nothing.
    func testRowsInACircleAreLeftAsCode() throws {
        var data = Self.image()
        Self.put(Self.row(0x0200, 0x5000), at: 0x5214, in: &data)       // leads to a row in the window's own page
        Self.put(Self.row(0x0200, 0x5000), at: 0x0200, in: &data)       // no stub in its 2 KB: no row
        XCTAssertEqual(try ECFirmware(slice: data).pageCalls?.rows.count, 5)
        // A stub in the first 2 KB, so that rows stand in the window.
        Self.put(Self.stub(-2), at: 0x0100, in: &data)
        Self.put(Self.row(0x0200, 0x0100), at: 0x0200, in: &data)       // itself
        Self.put(Self.row(0x0308, 0x0100), at: 0x0300, in: &data)       // each other
        Self.put(Self.row(0x0300, 0x0100), at: 0x0308, in: &data)
        Self.put(Self.row(0x0400, 0x0100), at: 0x0310, in: &data)       // code
        Self.put(Self.row(0x0310, 0x0100), at: 0x0318, in: &data)       // a row that ends in code
        let calls = try XCTUnwrap(try ECFirmware(slice: data).pageCalls)
        XCTAssertEqual(calls.rowsNotRead, [0x0200, 0x0300, 0x0308, 0x5214])
        XCTAssertTrue(Set(calls.rows.map(\.at)).isSuperset(of: [0x0310, 0x0318, 0x5200]))
    }

    /// Damaged bytes are refused or read, and never end the process.
    func testDamagedImages() {
        let whole = Self.image(size: 0x30000)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ below: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(below))
        }
        var read = 0
        for round in 0..<160 {
            var data = whole
            // The places that decide are changed as often as all the others.
            for _ in 0..<random(24) {
                let near = [0, 0x0F80, 0x4000, 0x5000, 0x5200, 0x8003, 0x16E6E][random(7)] + random(0x100)
                data[random(2) == 0 ? near : random(data.count)] = UInt8(random(256))
            }
            if round % 2 == 0 { data = data.prefix(random(data.count + 1)) }
            if let firmware = try? ECFirmware(slice: data) {
                read += 1
                XCTAssertLessThanOrEqual(firmware.parts.last?.range.upperBound ?? 0, data.count)
                XCTAssertFalse(firmware.moduleName.isEmpty)
            }
            _ = ECFirmware.pagedImage(data)
        }
        XCTAssertGreaterThan(read, 10, "some are still images")
    }

    func testBanksAndParts() throws {
        let banking = try XCTUnwrap(ECFirmware(slice: Self.image()).family.banking)
        let firmware = try ECFirmware(slice: Self.image())
        XCTAssertEqual(banking.bankCount(imageSize: firmware.image.count), 6)
        XCTAssertEqual(banking.offset(bank: 0, address: 0), 0x10000)
        XCTAssertEqual(banking.offset(bank: 5, address: 0x1234), 0x25234)
        XCTAssertNil(banking.bankAddress(offset: 0x3FFF))
        XCTAssertNil(banking.bankAddress(offset: 0xFFFF))
        XCTAssertEqual(banking.bankAddress(offset: 0x16E62)?.bank, 1)
        XCTAssertEqual(banking.bankAddress(offset: 0x16E62)?.address, 0x2E62)
        XCTAssertEqual(firmware.parts.map(\.range), [0..<0x0F82, 0x0F82..<0x0F90, 0x0F90..<0x26AD0, 0x26AD0..<0x28000])
        XCTAssertEqual(firmware.parts.map(\.kind), [.code, .signature, .code, .free])
    }

    func testAnITEImageIsStillITEs() {
        var data = Data(repeating: 0, count: 0x5000)
        data[0] = 0x02
        data.replaceSubrange(0x50..<0x58, with: Array("ITE EC-V".utf8))
        XCTAssertEqual(ECChipFamily.family(of: data), .ite8051)
    }
}
