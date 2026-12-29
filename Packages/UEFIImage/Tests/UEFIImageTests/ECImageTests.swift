import XCTest
@testable import UEFIImage

/// A block of EC firmware holding more than one image: a row per image,
/// padding between them, and a copy told by its bytes (`UEFI_IMAGE_FORMAT.md`
/// §9).
final class ECImageTests: XCTestCase {
    /// An image with the `PHCM` header and `length` bytes of something
    /// that is not the erase byte.
    private static func phcm(length: Int, fill: UInt8 = 0x5A) -> [UInt8] {
        Array("PHCM".utf8) + [UInt8](repeating: fill, count: length - 4)
    }

    /// `parts` placed at their offsets in an erased block `size` long.
    private static func block(_ size: Int, _ parts: [(Int, [UInt8])]) -> [UInt8] {
        var bytes = [UInt8](repeating: 0xFF, count: size)
        for (at, part) in parts { bytes.replaceSubrange(at..<(at + part.count), with: part) }
        return bytes
    }

    /// An image with a descriptor whose EC region is `ec`, and nothing else.
    private func ecRegion(_ ec: [UInt8]) -> UEFINode {
        let start: UInt64 = 0x1000
        let range = start..<(start + UInt64(ec.count))
        let bytes = TestImage.intelImage(size: range.upperBound, regions: [(.ec, range)], contents: [.ec: ec])
        return UEFIParser.parse(bytes).roots[0].children.first { $0.kind == .region }!
    }

    func testEveryImageFoundIsARowAndWhatLiesBetweenIsPadding() {
        let region = ecRegion(Self.block(0x8000, [
            (0x0000, ITEFirmwareTests.image("ITE5507-SB-V0.67", length: 0x1800)),
            (0x3000, ITEFirmwareTests.image("ITE8380-EC-V1.43", length: 0x2100)),
        ]))
        // Each row names its chip; the block names none of them.
        XCTAssertEqual(region.name, "EC region")
        XCTAssertEqual(region.children.map(\.kind), [.ecImage, .padding, .ecImage, .padding])
        // An image runs to its last written byte, rounded up to 4 KiB.
        XCTAssertEqual(region.children.map(\.range), [
            0x1000..<0x3000, 0x3000..<0x4000, 0x4000..<0x7000, 0x7000..<0x9000,
        ])
        XCTAssertEqual(region.children.filter { $0.kind == .ecImage }.map(\.name),
                       ["ITE5507-SB-V0.67", "ITE8380-EC-V1.43"])
        XCTAssertTrue(region.children.allSatisfy { $0.kind != .ecImage || $0.isFixed })
    }

    /// The bytes that tell an ENE image, with one call into page 4: its last
    /// page ends at 0x14000 (`ECImageTests.ENEFirmwareTests` holds the rule).
    private static func ene(name: String = "ABC12") -> [UInt8] {
        var image = [UInt8](repeating: 0xFF, count: 0x14000)
        func put(_ bytes: [UInt8], at: Int) { image.replaceSubrange(at..<(at + bytes.count), with: bytes) }
        put([0x02, 0x0E, 0xE2], at: 0)
        put([0, 0, 0x06, 0x20, 0x18, 0x02, 0x09] + Array("904x".utf8) + [0, 0, 0], at: 0x0F82)
        put([0x1E, 0x18, 0x00, 0x41, 0x00, 0x0C] + Array(name.utf8) + [0, 0, 0], at: 0x4000)
        put([0xC0, 0x82, 0xC0, 0x83, 0x90, 0x10, 0x01, 0xE0, 0xD0, 0x83, 0xD0, 0x82, 0xC0, 0xE0, 0x74, 0xA9, 0xC0, 0xE0,
             0x74, 0xFD, 0xC0, 0xE0, 0xC0, 0x82, 0xC0, 0x83, 0x90, 0x10, 0x05, 0xE0, 0x24, 0x02, 0x90, 0x10, 0x01, 0xF0, 0x22],
            at: 0x5026)
        put([0x90, 0x00, 0x10, 0x01, 0x26], at: 0x5205)
        for number in 0..<32 { put([0x02, 0x90, UInt8(number)], at: 0x8003 + 8 * number) }
        put([0x22], at: 0x10010)
        return image
    }

    /// An ENE image is found at a 4 KiB boundary of a block and ends no later
    /// than its last page: what stands after it is another row.
    func testAnENEImageIsARowOfItsOwn() {
        let other = [UInt8](repeating: 0x01, count: 0x100)
        for start in [0, 0x4000] {
            let region = ecRegion(Self.block(0x20000, [(start, Self.ene()), (start + 0x14000, other)]))
            let image = region.children.first { $0.kind == .ecImage }
            XCTAssertEqual(image?.name, "ENE ABC12")
            XCTAssertEqual(image?.range.lowerBound, 0x1000 + UInt64(start))
            XCTAssertLessThanOrEqual(image?.range.upperBound ?? .max, 0x1000 + UInt64(start) + 0x14000)
            XCTAssertEqual(region.children.filter { $0.kind == .ecImage }.count, 1)
            XCTAssertFalse(region.children.last?.isErased ?? true, "the other bytes stay a row with data")
        }
        // Longer than the family's limit, by its records: no image, and no row
        // over bytes nobody read.
        var long = Self.ene()
        long.replaceSubrange(0x6000..<0x6011, with: [0x75, 0xF0, 0x80, 0xA4, 0xFF, 0xE4, 0x2F, 0xFF, 0xE5, 0xF0, 0x34, 0x00,
                                                     0xFE, 0xE4, 0x34, 0x04, 0xFD])
        XCTAssertFalse(ecRegion(Self.block(0x20000, [(0, long)])).children.contains { $0.name.hasPrefix("ENE") })
        // One byte short of the four signs is no image.
        var spoilt = Self.ene()
        spoilt[0x0F85] = 0x19
        XCTAssertFalse(ecRegion(Self.block(0x20000, [(0, spoilt)])).children.contains { $0.name.hasPrefix("ENE") })
    }

    /// A file made of places that look like an ENE image and are none costs a
    /// bounded number of whole reads: after `refusalLimit` no more are tried.
    func testLookAlikesAreTriedABoundedNumberOfTimes() {
        // At each 4 KiB: the reset, the record and the vectors, and no stub.
        var page = [UInt8](repeating: 0x5A, count: 0x1000)
        page[0] = 0x02
        page.replaceSubrange(0x0F82..<0x0F89, with: [0, 0, 0x06, 0x20, 0x18, 0x02, 0x09])
        for number in 0..<32 { page[3 + 8 * number] = 0x02 }
        func block(_ pages: Int) -> [UInt8] {
            // Apart, or a look-alike would find the image's stub in its own 64 KB.
            Array(repeatElement(page, count: pages).joined()) + [UInt8](repeating: 0x5A, count: 0x20000) + Self.ene()
        }
        // The last eight have no page of vectors behind them, and are not read whole.
        let few = ecRegion(block(ECImage.refusalLimit + 7)), many = ecRegion(block(ECImage.refusalLimit + 8))
        XCTAssertTrue(few.children.contains { $0.name == "ENE ABC12" })
        XCTAssertFalse(many.children.contains { $0.name == "ENE ABC12" })
    }

    /// A copy is as long as what it copies: what follows it — a log — stays
    /// padding with data in it.
    func testACopyIsAsLongAsItsOriginal() {
        let image = Self.phcm(length: 0x1F00)
        let log = [UInt8](repeating: 0x01, count: 0x100)
        let region = ecRegion(Self.block(0x8000, [(0x0000, image), (0x2000, image), (0x6000, log)]))
        let rows = region.children

        XCTAssertEqual(region.name, "EC region")
        XCTAssertEqual(rows.map(\.kind), [.ecImage, .ecImage, .padding])
        XCTAssertEqual(rows.map(\.range), [0x1000..<0x3000, 0x3000..<0x5000, 0x5000..<0x9000])
        XCTAssertEqual(rows[0].name, "PHCM image")
        XCTAssertNil(rows[0].subtype)
        XCTAssertEqual(rows[1].subtype, ECImage.copySubtype)
        XCTAssertFalse(rows[2].isErased)

        let found = ECImage.all(in: region.body, reader: ImageReader(TestImage.intelImage(
            size: 0x9000, regions: [(.ec, 0x1000..<0x9000)],
            contents: [.ec: Self.block(0x8000, [(0x0000, image), (0x2000, image), (0x6000, log)])]
        )))
        XCTAssertEqual(found.map(\.written), [0x1F00, 0x1F00])
        XCTAssertEqual(found.map(\.copyOf), [nil, 0x1000])
    }

    /// Bytes that only resemble an earlier image are not a copy of it.
    func testAnImageThatDiffersIsNoCopy() {
        let region = ecRegion(Self.block(0x4000, [
            (0x0000, Self.phcm(length: 0x800)),
            (0x2000, Self.phcm(length: 0x800, fill: 0x5B)),
        ]))
        XCTAssertEqual(region.children.filter { $0.kind == .ecImage }.map(\.subtype), [nil, nil])
    }

    /// Padding holding two images is "EC firmware", and its rows say which.
    func testPaddingWithSeveralImagesNamesNoneOfThem() {
        var bytes = [UInt8](repeating: 0xFF, count: 0x10000)
        bytes.replaceSubrange(0..<0x1000, with: ITEFirmwareTests.image("ITE5507-SB-V0.67"))
        bytes.replaceSubrange(0x2000..<0x3000, with: ITEFirmwareTests.image("ITE8380-EC-V0.00"))
        bytes.replaceSubrange(0xF000..<0x10000, with: TestImage.volume(length: 0x1000, lastFile: TestImage.volumeTopFile()))
        let padding = UEFIParser.parse(bytes).roots[0].children[0]
        XCTAssertEqual(padding.name, "EC firmware")
        XCTAssertTrue(ECImage.isECFirmwarePadding(padding))
        XCTAssertEqual(padding.children.filter { $0.kind == .ecImage }.map(\.name),
                       ["ITE5507-SB-V0.67", "ITE8380-EC-V0.00"])
    }

    /// An AMD board keeps the PSP's directories after its EC image in the
    /// same padding, as the G733PYV, GA403UU and GV302XV do: the image ends
    /// before the first, and what follows stays padding for the microcode
    /// scan to read.
    func testAnImageEndsBeforeAnAMDDirectory() {
        var bytes = [UInt8](repeating: 0xFF, count: 0x10000)
        bytes.replaceSubrange(0..<4, with: [0xAA, 0x55, 0xAA, 0x55])
        bytes.replaceSubrange(0x1000..<0x2000, with: ITEFirmwareTests.image("ITE EC-V14.6"))
        bytes.replaceSubrange(0x5000..<0x5010, with: Array("$PSP".utf8) + [UInt8](repeating: 0x11, count: 12))
        bytes.replaceSubrange(0x9000..<0x9100, with: [UInt8](repeating: 0x22, count: 0x100))
        bytes.replaceSubrange(0xF000..<0x10000, with: TestImage.volume(length: 0x1000, lastFile: TestImage.volumeTopFile()))
        let padding = UEFIParser.parse(bytes).roots[0].children[0]

        XCTAssertEqual(padding.name, "Padding")
        XCTAssertEqual(padding.children.map(\.name), ["Padding", "EC firmware (ITE EC-V14.6)", "Padding"])
        XCTAssertEqual(padding.children.map(\.range), [0..<0x1000, 0x1000..<0x2000, 0x2000..<0xF000])
    }

    /// One image at the block's start is the common case: the block is
    /// named by it, keeps its length as a row would, and gets no rows.
    func testASingleImageAtTheStartAddsNoRows() {
        let region = ecRegion(Self.block(0x4000, [(0x0000, Self.phcm(length: 0x1800))]))
        XCTAssertEqual(region.name, "EC region (PHCM image)")
        XCTAssertEqual(region.namedImageLength, 0x2000)
        XCTAssertTrue(region.children.isEmpty)
    }

    /// Blocks that name no single image carry no length for one.
    func testOnlyABlockNamedAfterOneImageKeepsItsLength() {
        let several = ecRegion(Self.block(0x4000, [(0x0000, Self.phcm(length: 0x800)),
                                                   (0x2000, Self.phcm(length: 0x800))]))
        XCTAssertNil(several.namedImageLength)
        XCTAssertTrue(several.children.allSatisfy { $0.namedImageLength == nil })
    }

    /// One image further in gets a row, so the bytes before it are seen.
    func testASingleImageFurtherInIsARow() {
        let region = ecRegion(Self.block(0x4000, [(0x0000, [0x12, 0x34]), (0x1000, Self.phcm(length: 0x800))]))
        XCTAssertEqual(region.children.map(\.kind), [.padding, .ecImage, .padding])
        XCTAssertFalse(region.children[0].isErased)
    }

    /// An EC region with no image it knows stays as it was.
    func testAnEmptyECRegionStaysAsItWas() {
        let region = ecRegion([UInt8](repeating: 0xFF, count: 0x2000))
        XCTAssertEqual(region.name, "EC region")
        XCTAssertTrue(region.children.isEmpty)
    }

    /// An image classifies as UEFITool's padding.
    func testAnImageClassifiesAsPadding() {
        let region = ecRegion(Self.block(0x4000, [(0x1000, Self.phcm(length: 0x800))]))
        let image = region.children.first { $0.kind == .ecImage }!
        XCTAssertEqual(image.uefiItemType, UEFITypes.Item.padding.rawValue)
        XCTAssertEqual(image.uefiItemSubtype, UEFITypes.Sub.dataPadding)
    }

    /// An ITE image with a reset vector (`ECImage` reads it), `code` bytes of
    /// code after the version, and the rest erased.
    private static func iteNDS32(code: Int, size: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0xFF, count: size)
        bytes.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x00])
        bytes.replaceSubrange(0x80..<0x90, with: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0x94, 0x85, 0x12,
                                                  0x5A, 0x5A, 0xAA, 0xAF, 0x55, 0x55])
        bytes.replaceSubrange(0x90..<0xA0, with: Array("ITE8380-EC-V9.99".utf8))
        for at in 0xA0..<(0xA0 + code) { bytes[at] = 0x11 }
        return bytes
    }

    /// An image `ECImage` reads is cut into its parts under the row that
    /// names it; an image it does not (a `PHCM` one) has none.
    func testAnNDS32ImageShowsItsParts() {
        let region = ecRegion(Self.iteNDS32(code: 0x160, size: 0x4000))
        XCTAssertEqual(region.name, "EC region (ITE8380-EC-V9.99)")
        XCTAssertEqual(region.children.map { ECImagePart.kind(of: $0) }, [.vectors, .signature, .code, .free])
        XCTAssertEqual(region.children.map(\.name),
                       ["Vector table", "Signature and version", "Code and constants", "Free space"])
        XCTAssertEqual(region.children.map(\.range.count), [0x80, 0x20, 0x160, 0x4000 - 0x200])
        XCTAssertEqual(region.children.first?.range.lowerBound, region.body.lowerBound)
        XCTAssertTrue(region.children.allSatisfy { $0.isFixed && $0.uefiItemType == UEFITypes.Item.padding.rawValue })
        XCTAssertTrue(region.children.last!.isErased)

        let several = ecRegion(Self.block(0x8000, [(0x0000, Self.iteNDS32(code: 0x100, size: 0x1000)),
                                                   (0x4000, Self.phcm(length: 0x800))]))
        let rows = several.children.filter { $0.kind == .ecImage }
        XCTAssertEqual(rows.map { $0.children.count }, [4, 0])
        XCTAssertEqual(rows[0].children.last?.range.upperBound, rows[0].body.upperBound)
    }

    /// The BIOS copy of `ITE8380-EC-V0.00` the analysis server opens
    /// (`GHIDRA_EC_MODULE`), in an EC region: its `.data` initializer is a
    /// part of its own.
    func testARealImageShowsItsDataInitializer() throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        let region = ecRegion(Array(try Data(contentsOf: URL(fileURLWithPath: path))))
        let start = region.body.lowerBound
        XCTAssertEqual(region.children.map { ECImagePart.kind(of: $0) },
                       [.vectors, .signature, .code, .dataInitializer, .free])
        XCTAssertEqual(region.children[3].range, (start + 0x24974)..<(start + 0x2497C))
        XCTAssertEqual(region.children[4].range.upperBound, start + 0x30000)
    }
}
