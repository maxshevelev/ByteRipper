import XCTest
import Foundation
@testable import MEFirmware

/// Unlock FD (`Design/ME_STRUCTURES.md`, "Opening the descriptor") over images
/// built here: the rights of every master there is, in every copy of the
/// descriptor, and the order for End of Manufacturing with its checksums.
final class DescriptorUnlockerTests: XCTestCase {
    private static let locked: [UInt32] = [0x00A0_0F00, 0x0040_0D00, 0x0080_0900, 0, 0x1001_0100, 0]
    private static let mfs = 0x4000, mfsSize = 0x18000, fitc = 0x1C000

    private func le(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> (8 * UInt32($0)) & 0xFF) } }

    private func descriptor(_ masters: [UInt32] = locked, copies: Int = 1, pages: Int = 1) -> Data {
        var page = [UInt8](repeating: 0xFF, count: 0x1000)
        page.replaceSubrange(0x10..<0x20, with: [0x5A, 0xA5, 0xF0, 0x0F, 3, 0, 4, 0, 8, 0, 0x10, 70, 0x30, 0, 0, 0])
        page.replaceSubrange(0x40..<0x44, with: [0, 0, UInt8(pages - 1), 0])
        for (index, word) in masters.enumerated() {
            page.replaceSubrange((0x80 + 4 * index)..<(0x84 + 4 * index), with: le(word))
        }
        var out = [UInt8](repeating: 0xFF, count: DescriptorUnlocker.descriptorLength)
        for copy in 0..<copies { out.replaceSubrange((copy * 0x1000)..<((copy + 1) * 0x1000), with: page) }
        return Data(out)
    }

    private func masters(_ data: Data, copy: Int = 0) -> [UInt32] {
        let bytes = [UInt8](data)
        return (0..<6).map { (index: Int) -> UInt32 in
            let at = copy * 0x1000 + 0x80 + 4 * index
            return bytes[at..<(at + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
    }

    /// Records by File ID: `eom`, `eom_config` where given, and `manuf_lock` = 1.
    private func stream(eom: UInt8, config: UInt16?) -> [UInt8] {
        var files: [(id: UInt32, content: [UInt8])] = [(0x1002_0000, [eom]), (0x1002_0100, [1])]
        if let config { files.append((0x1001_EE00, [UInt8(config & 0xFF), UInt8(config >> 8)])) }
        var head = le(UInt32(files.count)), body: [UInt8] = []
        let start = 4 + 12 * files.count
        for file in files {
            head += le(file.id) + le(UInt32(start + body.count)) + [UInt8(file.content.count), 0, 1, 0]
            body += file.content
        }
        return head + body
    }

    /// The same by name, as CSME 11 and 12 write it.
    private func namedStream(eom: UInt8) -> [UInt8] {
        func record(_ name: String, folder: Bool, offset: Int) -> [UInt8] {
            Array(name.utf8) + [UInt8](repeating: 0, count: 12 - name.utf8.count)
                + [0, 0, 0, folder ? 0x10 : 0, 0, 0, folder ? 0 : 1, 0, 0, 0, 0, 0] + le(UInt32(offset))
        }
        let rows: [(String, Bool)] = [("home", true), ("mca", true), ("eom", false), ("..", true), ("..", true)]
        let end = 4 + 0x1C * rows.count
        return le(UInt32(rows.count)) + rows.flatMap { record($0.0, folder: $0.1, offset: end) } + [eom]
    }

    private func partition(_ stream: [UInt8]) -> [UInt8] {
        let head = le(1) + [0, 0, 0, 0] + le(UInt32(stream.count))
        return le(1) + le(CRC32.crc32(Data(head))) + le(UInt32(stream.count))
            + le(CRC32.crc32(Data(stream))) + stream
    }

    private func region(major: Int, platform: Int, files: [(index: Int, content: [UInt8])],
                        fitc: [UInt8]? = nil) throws -> Data {
        var out = FPTFixture.fptRegion(entries: [
            ("FTPR", 0x2000, 0x1000, 0), ("MFS", UInt32(Self.mfs), UInt32(Self.mfsSize), 1),
            ("FITC", UInt32(Self.fitc), 0x1000, 1),
        ] + (major >= 15 ? [("EFS", 0x1D000, 0x13000, 1)] : []))
        out.append(Data(repeating: 0xFF, count: 0x1D000 - out.count))
        if major >= 15 { out.append(EFSTests.csme18Volume()) }
        out.replaceSubrange(0x2000..<0x2010, with: Data("$CPD".utf8) + Data(count: 8) + Data("FTPR".utf8))
        out.replaceSubrange(0x2100..<0x210A, with: Data("$MN2".utf8) + Data(count: 4) + Data([UInt8(major), 0]))
        let model = MFSVolumeInfo(
            pageSize: 0x2000, systemPageCount: 1, dataPageCount: 10, volumeSignatureValid: true,
            volumeSize: 0, computedVolumeSize: 0, fileRecordCount: 512, usedFileCount: 0,
            ftblDictionary: major < 13 ? 1 : 0x0A, ftblPlatform: platform, ftblReserved: 0,
            usesFTBL: major >= 13, files: [], fileChainsIntact: true)
        out.replaceSubrange(Self.mfs..<(Self.mfs + Self.mfsSize), with: Data(try XCTUnwrap(
            MFSBuilder.volume(size: Self.mfsSize, like: model, files: files, major: major))))
        if let fitc { out.replaceSubrange(Self.fitc..<(Self.fitc + fitc.count), with: fitc) }
        return out
    }

    private func applied(_ writes: [MERegionCleaner.Write], to data: Data) -> Data {
        var out = data
        for write in writes { out.replaceSubrange(write.offset..<(write.offset + write.bytes.count), with: write.bytes) }
        return out
    }

    private func refusal(_ descriptor: Data, _ region: Data) -> DescriptorUnlocker.Refusal? {
        do { _ = try DescriptorUnlocker.unlock(descriptor: descriptor, region: region); return nil } catch {
            return error as? DescriptorUnlocker.Refusal
        }
    }

    func testFrom15TheOrderIsClearedInThePartitionAsABuildWithoutItHasIt() throws {
        let on = try region(major: 16, platform: 0x10, files: [], fitc: partition(stream(eom: 1, config: 0x05)))
        let off = try region(major: 16, platform: 0x10, files: [], fitc: partition(stream(eom: 0, config: 0x04)))
        let outcome = try DescriptorUnlocker.unlock(descriptor: descriptor(), region: on)
        XCTAssertEqual(outcome.eom, .cleared)
        XCTAssertFalse(outcome.isInitialized)
        XCTAssertEqual(applied(outcome.regionWrites, to: on), off, "FlexibleEomSettings and manuf_lock stay")
        let opened = applied(outcome.descriptorWrites, to: descriptor())
        XCTAssertEqual(masters(opened), [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0, 0xFFFF_FFFF, 0])
        XCTAssertEqual(refusal(opened, off), .alreadyUnlocked)
    }

    func testUpTo14TheOrderIsClearedInFile7AsABuildWithoutItHasIt() throws {
        for (major, platform) in [(11, 0), (12, 0), (13, 1), (14, 2)] {
            func image(_ eom: UInt8) throws -> Data {
                try region(major: major, platform: platform, files: [
                    (6, [1, 2, 3]), (7, major < 13 ? namedStream(eom: eom) : stream(eom: eom, config: nil))])
            }
            let outcome = try DescriptorUnlocker.unlock(descriptor: descriptor(), region: image(1))
            XCTAssertEqual(outcome.eom, .cleared, "CSME \(major)")
            XCTAssertEqual(applied(outcome.regionWrites, to: try image(1)), try image(0), "CSME \(major)")
        }
    }

    func testOn11TheReservedByteOfAMasterStays() throws {
        let region = try region(major: 11, platform: 0, files: [(6, [1]), (7, namedStream(eom: 0))])
        let outcome = try DescriptorUnlocker.unlock(descriptor: descriptor(), region: region)
        XCTAssertEqual(outcome.eom, .alreadyOff)
        XCTAssertEqual(outcome.regionWrites, [])
        XCTAssertEqual(masters(applied(outcome.descriptorWrites, to: descriptor())),
                       [0xFFFF_FF00, 0xFFFF_FF00, 0xFFFF_FF00, 0, 0xFFFF_FF00, 0])
    }

    /// CSME 18 keeps a second copy a page further; what lies past the descriptor
    /// region is not one.
    func testEveryCopyInsideTheDescriptorRegionIsOpened() throws {
        for major in [18, 20] {
            let region = try region(major: major, platform: 0x12, files: [], fitc: partition(stream(eom: 0, config: 0)))
            let image = descriptor(copies: 3, pages: 2)
            let opened = applied(try DescriptorUnlocker.unlock(descriptor: image, region: region).descriptorWrites, to: image)
            XCTAssertEqual(masters(opened, copy: 0)[0], 0xFFFF_FFFF)
            XCTAssertEqual(masters(opened, copy: 1), masters(opened, copy: 0))
            XCTAssertEqual(masters(opened, copy: 2), Self.locked)
        }
    }

    /// The order alone, over rights that are open already.
    func testTheOrderAloneIsAReasonToWrite() throws {
        let region = try region(major: 15, platform: 4, files: [], fitc: partition(stream(eom: 1, config: 1)))
        let open = descriptor([0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0, 0xFFFF_FFFF, 0])
        let outcome = try DescriptorUnlocker.unlock(descriptor: open, region: region)
        XCTAssertFalse(outcome.opensRights)
        XCTAssertEqual(outcome.descriptorWrites, [])
        XCTAssertFalse(outcome.regionWrites.isEmpty)
    }

    /// A wrong checksum: the setting is not touched, and the outcome says so.
    func testADamagedConfigurationIsNotChanged() throws {
        var damaged = partition(stream(eom: 1, config: 1))
        damaged[20] ^= 0x40
        let outcome = try DescriptorUnlocker.unlock(
            descriptor: descriptor(), region: region(major: 15, platform: 4, files: [], fitc: damaged))
        XCTAssertEqual(outcome.eom, .notFound)
        XCTAssertEqual(outcome.regionWrites, [])
        XCTAssertTrue(outcome.opensRights)
        var chunk = try region(major: 14, platform: 2, files: [(6, [1]), (7, stream(eom: 1, config: nil))])
        let place = try XCTUnwrap(chunk.range(of: Data(stream(eom: 1, config: nil))))
        chunk[place.upperBound + 3] ^= 0xFF
        XCTAssertEqual(try DescriptorUnlocker.unlock(descriptor: descriptor(), region: chunk).eom, .notFound)
    }

    /// A wrong address in either copy would write over the straps or the regions.
    func testADamagedMapOfTheDescriptorIsRefused() throws {
        let region = try region(major: 18, platform: 0x12, files: [], fitc: partition(stream(eom: 1, config: 1)))
        let image = descriptor(copies: 2, pages: 2)
        XCTAssertNil(refusal(image, region))
        for copy in [0, 0x1000] {
            for (at, value) in [(0x18, 0x10), (0x18, 4), (0x18, 0), (0x16, 8), (0x14, 8), (0x1A, 8), (0x1C, 9)] {
                var damaged = image
                damaged[copy + at] = UInt8(value)
                XCTAssertEqual(refusal(damaged, region), .damagedDescriptor, "\(copy) \(at) \(value)")
            }
        }
    }

    /// From CSME 12 the low byte is part of the rights; the sixth word is a
    /// master's from CSME 18.
    func testTheLowByteAndTheSixthWordBelongToTheirGenerations() throws {
        let mains: [UInt32] = [0xFFFF_FF00, 0xFFFF_FF00, 0xFFFF_FF00, 0, 0xFFFF_FF00, 0x0040_0400]
        func opened(_ major: Int, _ platform: Int) throws -> [UInt32] {
            let region = try region(major: major, platform: platform, files: [])
            return masters(applied(try DescriptorUnlocker.unlock(descriptor: descriptor(mains), region: region)
                .descriptorWrites, to: descriptor(mains)))
        }
        XCTAssertEqual(try opened(16, 0x10), [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0, 0xFFFF_FFFF, 0x0040_0400])
        XCTAssertEqual(try opened(18, 0x12), [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0, 0xFFFF_FFFF, 0xFFFF_FFFF])
    }

    /// Bytes that are a part of others, and a region that cannot be judged.
    func testASliceReadsAsItsBytesAndADamagedRegionIsNotCalledUsed() throws {
        let region = try region(major: 16, platform: 0x10, files: [], fitc: partition(stream(eom: 1, config: 1)))
        let slice = (Data(repeating: 0, count: 7) + region).dropFirst(7)
        let whole = try DescriptorUnlocker.unlock(descriptor: descriptor(), region: region)
        XCTAssertEqual(try DescriptorUnlocker.unlock(descriptor: descriptor(), region: slice), whole)
        var damaged = region
        let anchor = try XCTUnwrap(FPTParser.findAnchor(in: region))
        damaged.replaceSubrange((anchor + 0x20 * 2 + 0xC)..<(anchor + 0x20 * 2 + 0x10), with: [0, 0x80, 2, 0])
        XCTAssertEqual((try? MERegionCleaner.clean(damaged, fileTable: nil)) == nil, true)
        XCTAssertFalse(try DescriptorUnlocker.unlock(descriptor: descriptor(), region: damaged).isInitialized)
    }

    func testWhatIsRefused() throws {
        let region = try region(major: 21, platform: 0x12, files: [], fitc: partition(stream(eom: 1, config: 1)))
        XCTAssertEqual(refusal(descriptor(), region), .unsupported(major: 21))
        XCTAssertEqual(refusal(Data(count: 0x4000), region), .noDescriptor)
        XCTAssertEqual(refusal(Data(), region), .noDescriptor)
        XCTAssertEqual(refusal(descriptor(), Data(count: 0x1000)), .unsupported(major: nil))
    }

    /// The order in file 7 decides on CSME 11 to 14 as the flag does from 15.
    func testTheOrderOfFile7IsPartOfTheVerdict() {
        func state(_ order: Bool?, open: Bool) -> ManufacturingState {
            ManufacturingDecoder.decide(.init(imageEOM: order, descriptorOpen: open, hasSwitch: true)).state
        }
        XCTAssertEqual(state(true, open: false), .willClose)
        XCTAssertEqual(state(true, open: true), .unexpectedCombination)
        XCTAssertEqual(state(false, open: true), .willNotClose)
        XCTAssertEqual(state(nil, open: true), .willNotClose)
        // CSME 13 can have the live record beside it: the build's order counts.
        for (config, order) in [(nil, true), (1, false)] as [(Int?, Bool)] {
            let (state, basis) = ManufacturingDecoder.decide(.init(
                imageEOMConfig: config, imageEOM: order, liveEOMConfig: 0, descriptorOpen: true, hasSwitch: true))
            XCTAssertEqual(state, .unexpectedCombination)
            XCTAssertEqual(basis.page, .imageConfiguration)
            XCTAssertEqual(basis.flexible, config.map { _ in 0 })
        }
    }
}
