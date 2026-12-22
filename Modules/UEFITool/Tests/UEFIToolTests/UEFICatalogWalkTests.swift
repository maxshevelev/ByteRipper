import Foundation
import XCTest
import CodeAnalysis
import ECImage
import FirmwareCompressionTestSupport
import UEFIImage
@testable import UEFITool

/// A dump's composition (`Design/CATALOG.md` C1, C2, C2a): each image of the
/// tree named as `ghidra_create` names a module of its bytes, an EC image in
/// a BIOS flash proposed as a cut and not listed, a chip read an `ec` dump.
final class UEFICatalogWalkTests: XCTestCase {
    private let dump = SHA256Digest(data: Data("dump".utf8))
    private let pe = Data([0x4D, 0x5A]) + Data(repeating: 1, count: 30)
    private let te = Data([0x56, 0x5A]) + Data(repeating: 2, count: 30)
    private let guid = EFIGUID(bytes: Array(0..<16))

    /// An FFS file holding one image section, its bytes at `at` in the file.
    private func file(_ name: String, type: UInt8, section: UInt8, at: UInt64, size: Int,
                      space: ByteSpace = .file) -> UEFINode {
        UEFINode(kind: .file, subtype: type, name: name, guid: guid, header: at..<(at + 0x18),
                 body: (at + 0x18)..<(at + 0x1C + UInt64(size)),
                 children: [UEFINode(kind: .section, subtype: section, name: section == 0x10 ? "PE32 image" : "TE image",
                                     header: (at + 0x18)..<(at + 0x1C), body: (at + 0x1C)..<(at + 0x1C + UInt64(size)),
                                     space: space)])
    }

    private func volume(_ files: [UEFINode]) -> UEFINode {
        UEFINode(kind: .volume, name: "Volume", header: 0..<0x48, body: 0x48..<0x1000, children: files)
    }

    /// The bytes of each node: the image for an image section, nothing else.
    private func bytes(_ map: [UInt64: Data]) -> (UEFINode) -> Data? {
        { node in map[node.body.lowerBound] }
    }

    func testEveryPE32AndTEImageIsAnEntryNamedByItsBytes() {
        let image = UEFIImage(size: 0x1000, roots: [volume([
            file("CpuPei", type: 0x06, section: 0x12, at: 0x100, size: te.count),
            file("BdsDxe", type: 0x07, section: 0x10, at: 0x200, size: pe.count)])])
        let result = UEFICatalogWalk.walk(dump: dump, image: image, bytesOf: bytes([0x11C: te, 0x21C: pe]))
        XCTAssertEqual(result.composition.profile, .uefi)
        XCTAssertEqual(result.composition.walk, UEFICatalogWalk.version)
        XCTAssertEqual(result.composition.entries.map(\.module), [SHA256Digest(data: te), SHA256Digest(data: pe)])
        XCTAssertEqual(result.composition.entries.map(\.kind), ["PEIM", "Driver"])
        XCTAssertEqual(result.composition.entries.map(\.name), ["CpuPei", "BdsDxe"])
        XCTAssertEqual(result.composition.entries[0].path, ["Volume", "CpuPei", "TE image"])
        XCTAssertEqual(result.composition.entries[0].guid, guid.description)
        XCTAssertTrue(result.cuts.isEmpty)
    }

    /// The bytes come through the decompressor, as the scan's do.
    func testAnImageInACompressedSectionIsAnEntry() {
        let stream = LZMATestEncoder.lzma([UInt8](te))
        let size = UInt32(4 + 5 + stream.count)
        var raw = (0..<3).map { UInt8((size >> (8 * UInt32($0))) & 0xFF) } + [0x01]
        raw += (0..<4).map { UInt8((UInt32(te.count) >> (8 * UInt32($0))) & 0xFF) }
        raw.append(0x02)
        raw += stream
        let child = UEFINode(kind: .section, subtype: 0x12, name: "TE image", header: 0..<0, body: 0..<UInt64(te.count),
                             space: .decompressed(chain: [0]))
        let compressed = UEFINode(kind: .section, subtype: 0x01, name: "LZMA compressed section", header: 0..<9,
                                  body: 9..<UInt64(raw.count),
                                  compression: SectionCompression(algorithm: "LZMA", decodes: true), children: [child])
        let module = UEFINode(kind: .file, subtype: 0x06, name: "PlatformPei", header: 0..<0, body: 0..<UInt64(raw.count),
                              children: [compressed])
        let image = UEFIImage(size: UInt64(raw.count), roots: [module])
        let readers = SpaceReaders(file: ImageReader(raw))
        let result = UEFICatalogWalk.walk(dump: dump, image: image) { node in
            guard let reader = readers.reader(for: node.space), let data = reader.bytes(node.body) else { return nil }
            return Data(data)
        }
        XCTAssertEqual(result.composition.entries.map(\.module), [SHA256Digest(data: te)])
        XCTAssertEqual(result.composition.entries.first?.name, "PlatformPei")
    }

    /// One module twice in one image is two places of one module (C2).
    func testOneModuleTwiceIsTwoPlaces() {
        let image = UEFIImage(size: 0x1000, roots: [volume([
            file("A", type: 0x06, section: 0x12, at: 0x100, size: te.count),
            file("A", type: 0x06, section: 0x12, at: 0x300, size: te.count)])])
        let entries = UEFICatalogWalk.walk(dump: dump, image: image, bytesOf: bytes([0x11C: te, 0x31C: te]))
            .composition.entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(Set(entries.map(\.module)).count, 1)
        XCTAssertEqual(entries.map(\.occurrence), [[0, 0, 0], [0, 1, 0]], "the second file of that name")
        XCTAssertEqual(CatalogUnion([UEFICatalogWalk.walk(dump: dump, image: image, bytesOf: bytes([0x11C: te, 0x31C: te]))
            .composition]).members[0].places.count, 2)
    }

    /// A volume twice, every name the same: each copy's image has a place of
    /// its own.
    func testTwoCopiesOfAVolumeAreTwoPlaces() {
        let image = UEFIImage(size: 0x2000, roots: [
            volume([file("A", type: 0x06, section: 0x12, at: 0x100, size: te.count)]),
            volume([file("A", type: 0x06, section: 0x12, at: 0x300, size: te.count)])])
        let entries = UEFICatalogWalk.walk(dump: dump, image: image, bytesOf: bytes([0x11C: te, 0x31C: te]))
            .composition.entries
        XCTAssertEqual(entries.map(\.path), [["Volume", "A", "TE image"], ["Volume", "A", "TE image"]])
        XCTAssertEqual(entries.map(\.occurrence), [[0, 0, 0], [1, 0, 0]])
    }

    // MARK: - EC

    /// An ITE NDS32 image of 0x200 bytes, the rest erased, the byte at +0x8D
    /// as the BIOS copy has it; with `runtime`, a chip read of 0x30000 bytes
    /// whose EC run-time area (from 0x2A000) holds that byte.
    private static func ecSlice(runtime: UInt8? = nil) -> Data {
        var data = Data(repeating: 0xFF, count: runtime == nil ? 0x4000 : 0x30000)
        if let runtime { data.replaceSubrange(0x2A000..<0x30000, with: Data(repeating: runtime, count: 0x6000)) }
        data.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x00])
        data.replaceSubrange(0x80..<0x90, with: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0x94, 0x85, 0x12,
                                                 0x5A, 0x5A, 0xAA, 0xAF, 0x55, 0x55])
        data.replaceSubrange(0x90..<0xA0, with: Array("ITE8380-EC-V9.99".utf8))
        for at in 0xA0..<0x200 { data[at] = 0x11 }
        return data
    }

    private static func ecNode(at: UInt64, size: Int) -> UEFINode {
        UEFINode(kind: .padding, name: "EC firmware (ITE8380-EC-V9.99)", header: at..<at, body: at..<(at + UInt64(size)),
                 children: [UEFINode(kind: .ecImagePart, subtype: ECPart.Kind.vectors.rawValue, name: "Vector table",
                                     header: at..<at, body: at..<(at + 0x80), isFixed: true)])
    }

    /// A chip read is an `ec` dump whose one entry is E1's module: [0, extent)
    /// with the rewritten byte cleared. The chip's own copy is the same module.
    func testAChipReadIsAnECDumpOfE1sModule() throws {
        let slice = Self.ecSlice()
        let firmware = try ECFirmware(slice: slice)
        let image = UEFIImage(size: UInt64(slice.count), roots: [Self.ecNode(at: 0, size: slice.count)])
        let result = UEFICatalogWalk.walk(dump: dump, image: image) { _ in slice }
        XCTAssertEqual(result.composition.profile, .ec)
        XCTAssertEqual(result.composition.entries, [CatalogEntry(
            module: try XCTUnwrap(SHA256Digest(hex: firmware.sha256)), name: firmware.moduleName, kind: "EC",
            offset: 0, extent: 0x200)])
        var rewritten = slice
        rewritten[0x8D] = 0x00
        XCTAssertEqual(UEFICatalogWalk.walk(dump: dump, image: image) { _ in rewritten }.composition.entries,
                       result.composition.entries)
    }

    /// Two chip reads of one EC version differing only in the EC's run-time
    /// area, past E1's extent: one module, and their union says nothing
    /// differs (C4).
    func testTwoReadsDifferingPastTheExtentAgree() throws {
        let image = UEFIImage(size: 0x30000, roots: [Self.ecNode(at: 0, size: 0x30000)])
        let one = SHA256Digest(data: Data("read one".utf8)), two = SHA256Digest(data: Data("read two".utf8))
        XCTAssertTrue(try ECFirmware(slice: Self.ecSlice(runtime: 0x11)).chipRead)
        let first = UEFICatalogWalk.walk(dump: one, image: image) { _ in Self.ecSlice(runtime: 0x11) }.composition
        let second = UEFICatalogWalk.walk(dump: two, image: image) { _ in Self.ecSlice(runtime: 0x22) }.composition
        XCTAssertEqual(first.entries.first?.extent, 0x200)
        XCTAssertEqual(first.entries, second.entries)
        let union = CatalogUnion([first, second])
        XCTAssertEqual(union.members.count, 1)
        XCTAssertEqual(union.differs[one], [])
        XCTAssertEqual(union.differs[two], [])
    }

    /// An EC image in a BIOS flash is not the BIOS's: it is proposed as a cut,
    /// and the cut, walked, is an `ec` dump of the same module (C2a).
    func testAnECImageInABIOSIsACutNotAnEntry() throws {
        let slice = Self.ecSlice()
        var flash = Data(repeating: 0xFF, count: 0x8000)
        flash.replaceSubrange(0x1C..<(0x1C + te.count), with: te)
        flash.replaceSubrange(0x4000..<0x8000, with: slice)
        let image = UEFIImage(size: 0x8000, roots: [
            file("CpuPei", type: 0x06, section: 0x12, at: 0, size: te.count), Self.ecNode(at: 0x4000, size: 0x4000)])
        let result = UEFICatalogWalk.walk(dump: dump, image: image) { node in
            Data(flash[Int(node.body.lowerBound)..<Int(node.body.upperBound)])
        }
        XCTAssertEqual(result.composition.profile, .uefi)
        XCTAssertEqual(result.composition.entries.map(\.kind), ["PEIM"])
        XCTAssertEqual(result.cuts, [CatalogCut(from: dump, offset: 0x4000, size: 0x4000)])
        let cut = Data(flash[0x4000..<0x8000])
        let walked = UEFICatalogWalk.walk(dump: SHA256Digest(data: cut),
                                          image: UEFIImage(size: 0x4000, roots: [Self.ecNode(at: 0, size: 0x4000)])) { _ in cut }
        XCTAssertEqual(walked.composition.profile, .ec)
        XCTAssertEqual(walked.composition.entries.first?.module.hex, try ECFirmware(slice: slice).sha256)
    }

    func testADumpWithNoImageIsOther() {
        let image = UEFIImage(size: 0x1000, roots: [UEFINode(kind: .padding, name: "Padding", header: 0..<0, body: 0..<0x1000)])
        let result = UEFICatalogWalk.walk(dump: dump, image: image) { _ in Data(repeating: 0, count: 0x1000) }
        XCTAssertEqual(result.composition.profile, .other)
        XCTAssertTrue(result.composition.entries.isEmpty)
    }
}
