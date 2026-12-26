import XCTest
import Foundation
@testable import MEFirmware

/// Clean ME Region (`Design/ME_CLEANING.md`) over regions built here: what a
/// platform wrote goes, what the image keeps stays, and a region that cannot be
/// made whole is refused. The rules themselves were read from dumps; no dump is
/// in the repository, so the checks against factory images are the document's §5.
final class MERegionCleanerTests: XCTestCase {
    private static let intel = [UInt8]((0..<700).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    private static let oem = [UInt8]((0..<300).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 1) })
    private static let mfs = 0x4000, mfsSize = 0x18000, flog = 0x1C000, ivbp = 0x1D000, psvn = 0x1E000
    private static let uep = 0x20000

    /// The bits a platform sets in `UEP`, and where its checksummed part ends.
    private static let uepRules: [Int: (bits: [(Int, UInt8)], end: Int)] = [
        12: ([(0xC8, 3), (0x158, 3), (0x1E8, 3)], 0x208),
        13: ([(0x7C, 3), (0x15C, 3), (0x238, 3)], 0x308),
        14: ([(0xC8, 3), (0x158, 3), (0x1E8, 3)], 0x208),
    ]

    private func volume(major: Int, platform: Int, files: [(index: Int, content: [UInt8])]) throws -> Data {
        let model = MFSVolumeInfo(
            pageSize: 0x2000, systemPageCount: 1, dataPageCount: 10, volumeSignatureValid: true,
            volumeSize: 0, computedVolumeSize: 0, fileRecordCount: 512, usedFileCount: 0,
            ftblDictionary: major < 13 ? 1 : 0x0A, ftblPlatform: platform, ftblReserved: 0,
            usesFTBL: major >= 13, files: [], fileChainsIntact: true)
        return Data(try XCTUnwrap(MFSBuilder.volume(size: Self.mfsSize, like: model, files: files, major: major)))
    }

    /// A region of `major` as the factory writes it: files 6 and 7, the data
    /// areas erased, `UEP` with its second half never written.
    private func factory(major: Int, platform: Int, files: [(index: Int, content: [UInt8])]? = nil,
                         named: [UInt8]? = MERegionCleanerTests.intel) throws -> Data {
        var out = FPTFixture.fptRegion(entries: [
            ("FTPR", 0x2000, 0x1000, 0), ("MFS", UInt32(Self.mfs), UInt32(Self.mfsSize), 1),
            ("FLOG", UInt32(Self.flog), 0x1000, 1), ("IVBP", UInt32(Self.ivbp), 0x1000, 1),
            ("PSVN", UInt32(Self.psvn), 0x1000, 1), ("UEP", UInt32(Self.uep), 0x2000, 1),
        ])
        out.append(Data(repeating: 0xFF, count: 0x22000 - out.count))
        out.replaceSubrange(0x2000..<0x2010, with: Data("$CPD".utf8) + Data(count: 8) + Data("FTPR".utf8))
        out.replaceSubrange(0x2100..<0x210A, with: Data("$MN2".utf8) + Data(count: 4) + Data([UInt8(major), 0]))
        if let named { out.replaceSubrange(0x2200..<0x2220, with: Digest.sha256(Data(named))) }
        out.replaceSubrange(Self.mfs..<(Self.mfs + Self.mfsSize), with: try volume(
            major: major, platform: platform, files: files ?? [(6, Self.intel), (7, Self.oem)]))
        if let rule = Self.uepRules[major] {
            out.replaceSubrange(Self.uep..<(Self.uep + 4), with: Data("$UEP".utf8))
            for at in (Self.uep + 6)..<(Self.uep + rule.end) { out[at] = 0 }
            sealUEP(&out, end: rule.end)
        }
        return out
    }

    private func sealUEP(_ region: inout Data, end: Int) {
        let crc = MFSBuilder.crc16([UInt8](region[(Self.uep + 6)..<(Self.uep + end)])[...])
        region[Self.uep + 4] = UInt8(crc & 0xFF)
        region[Self.uep + 5] = UInt8(crc >> 8)
    }

    /// The same region after a platform has run on it.
    private func used(_ factory: Data, major: Int, platform: Int,
                      files: [(index: Int, content: [UInt8])]? = nil) throws -> Data {
        var out = factory
        out.replaceSubrange(Self.mfs..<(Self.mfs + Self.mfsSize), with: try volume(
            major: major, platform: platform,
            files: files ?? [(6, Self.intel), (7, Self.oem), (9, [1, 2, 3]), (40, [UInt8](repeating: 9, count: 200))]))
        for area in [Self.flog, Self.ivbp, Self.psvn] {
            for at in area..<(area + 0x40) { out[at] = UInt8(at & 0x7F) }
        }
        if let rule = Self.uepRules[major] {
            for (offset, mask) in rule.bits { out[Self.uep + offset] |= mask }
            sealUEP(&out, end: rule.end)
            for at in (Self.uep + 0x1000)..<(Self.uep + 0x1100) { out[at] = 0x33 }
        }
        return out
    }

    private func applied(_ outcome: MERegionCleaner.Outcome, to region: Data) -> Data {
        var out = region
        for write in outcome.writes {
            out.replaceSubrange(write.offset..<(write.offset + write.bytes.count), with: write.bytes)
        }
        return out
    }

    private func refusal(_ region: Data) -> MERegionCleaner.Refusal? {
        do { _ = try MERegionCleaner.clean(region, fileTable: nil); return nil } catch {
            return error as? MERegionCleaner.Refusal
        }
    }

    func testAUsedRegionReturnsToTheFactoryBytes() throws {
        for (major, platform) in [(12, 0), (13, 1), (13, 0x11), (14, 2)] {
            let factory = try factory(major: major, platform: platform)
            let outcome = try MERegionCleaner.clean(used(factory, major: major, platform: platform), fileTable: nil)
            XCTAssertEqual(outcome.major, major)
            XCTAssertEqual(outcome.areas, ["MFS", "FLOG", "IVBP", "PSVN", "UEP"], "CSME \(major)")
            XCTAssertEqual(applied(outcome, to: try used(factory, major: major, platform: platform)), factory,
                           "CSME \(major)")
            XCTAssertEqual(outcome.isUnproven, major == 13)
        }
    }

    func testTheMarksBeforePSVNAreErasedOn11() throws {
        let factory = try factory(major: 11, platform: 0)
        var used = try used(factory, major: 11, platform: 0)
        for distance in [0x7D, 0x57] { for k in 0..<5 { used[Self.psvn - distance + k] = 0x5A } }
        XCTAssertEqual(applied(try MERegionCleaner.clean(used, fileTable: nil), to: used), factory)
    }

    func testACleanedRegionIsClean() throws {
        XCTAssertEqual(refusal(try factory(major: 14, platform: 2)), .alreadyClean)
    }

    func testIsCleanTellsAUsedRegionFromAFactoryOne() throws {
        let clean = try factory(major: 12, platform: 0)
        var used = clean
        used[Self.flog] = 0
        XCTAssertTrue(MERegionCleaner.isClean(clean))
        XCTAssertFalse(MERegionCleaner.isClean(used))
        XCTAssertFalse(MERegionCleaner.isClean(Data(repeating: 0xFF, count: 0x1000)))
    }

    /// A legacy stream is a flat list: a folder's row opens it, ".." leaves it.
    func testAConfigurationStreamsFilesHaveTheirWholePaths() {
        func record(_ name: String, folder: Bool = false) -> MFSConfigRecord {
            MFSConfigRecord(name: name, isFolder: folder, size: folder ? 0 : 1, offset: 0, unixRights: 0,
                            integrityProtection: false, encryptionProtection: false, antiReplayProtection: false,
                            oemConfigurable: false, mcaConfigurable: false, reserved: 0,
                            ownerUserID: 0, ownerGroupID: 0)
        }
        let stream = MFSConfiguration(owningFile: 7, records: [
            record("home", folder: true), record("amt", folder: true), record("acl", folder: true),
            record("tnf0"), record("..", folder: true), record("wol"), record("..", folder: true),
            record("mca", folder: true), record("eom"), record("..", folder: true), record("..", folder: true),
        ])
        XCTAssertEqual(stream.files.map(\.path), ["/home/amt/acl/tnf0", "/home/amt/wol", "/home/mca/eom"])
    }

    func testTheStagesAreToldInOrder() throws {
        var used = try factory(major: 12, platform: 0)
        used[Self.flog] = 0
        var stages: [MERegionCleaner.Stage] = []
        _ = try MERegionCleaner.clean(used, fileTable: nil) { stages.append($0) }
        XCTAssertEqual(stages, [.checking, .erasing, .buildingMFS, .comparing])
    }

    func testTheOffsetsAreThoseOfTheBytesGiven() throws {
        let factory = try factory(major: 14, platform: 2)
        let padding = Data(repeating: 0xFF, count: 0x3000)
        let image = padding + (try used(factory, major: 14, platform: 2))
        XCTAssertEqual(applied(try MERegionCleaner.clean(image, fileTable: nil), to: image), padding + factory)
    }

    /// A sensor configuration: its tag, its length, a second tag, the content.
    private func sensors(_ length: Int, fill: UInt8, tag: UInt8 = 0x1B) -> [UInt8] {
        [5, 0, UInt8(length & 0xFF), UInt8(length >> 8), 0, tag, 0, 4]
            + [UInt8](repeating: fill, count: length - 8)
    }

    private func le(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /// File 7 with the sensor configuration between two other files: named
    /// records on CSME 12, numbered ones on 14.
    private func oemStream(major: Int, _ body: [UInt8]) -> [UInt8] {
        let before: [UInt8] = [1, 2, 3], after: [UInt8] = [4, 5]
        if major >= 13 {
            let start = 4 + 3 * 12
            return le(3, 4)
                + le(0x1003_A080, 4) + le(start, 4) + le(before.count, 2) + le(1, 2)
                + le(0x1000_2100, 4) + le(start + 3, 4) + le(body.count, 2) + le(1, 2)
                + le(0x1003_A100, 4) + le(start + 3 + body.count, 4) + le(after.count, 2) + le(1, 2)
                + before + body + after
        }
        func record(_ name: String, folder: Bool = false, size: Int = 0, offset: Int = 0) -> [UInt8] {
            [UInt8](name.utf8) + [UInt8](repeating: 0, count: 12 - name.utf8.count)
                + le(0, 2) + le(folder ? 0x1000 : 0, 2) + le(1, 2) + le(size, 2) + le(0, 4) + le(offset, 4)
        }
        let start = 4 + 7 * 28
        return le(7, 4) + record("home", folder: true) + record("first", size: 3, offset: start)
            + record("ish_srv", folder: true) + record("INTC_pdt", size: body.count, offset: start + 3)
            + record("..", folder: true) + record("last", size: 2, offset: start + 3 + body.count)
            + record("..", folder: true) + before + body + after
    }

    /// The files a platform adds, its own copy of the configuration among them.
    private func runningFiles(major: Int, _ body: [UInt8]) -> [(index: Int, content: [UInt8])] {
        let table = [UInt8](repeating: 0x77, count: 0x28)
        if major >= 13 { return [(257, body + table)] }
        func row(_ index: Int, _ name: String, folder: Bool = false) -> [UInt8] {
            le(index, 4) + le(0x200 | (folder ? 0x4000 : 0), 2) + le(0, 10)
                + [UInt8](name.utf8) + [UInt8](repeating: 0, count: 12 - name.utf8.count)
        }
        return [
            (8, row(8, ".", folder: true) + row(8, "..", folder: true) + row(30, "ish_srv", folder: true) + table),
            (30, row(30, ".", folder: true) + row(8, "..", folder: true) + row(31, "INTC_pdt") + table),
            (31, body + table),
        ]
    }

    private func cleaned(major: Int, platform: Int, oem: [UInt8], running: [UInt8]) throws -> Data {
        let factory = try factory(major: major, platform: platform, files: [(6, Self.intel), (7, oem)])
        let used = try used(factory, major: major, platform: platform,
                            files: [(6, Self.intel), (7, oem)] + runningFiles(major: major, running))
        return applied(try MERegionCleaner.clean(used, fileTable: nil), to: used)
    }

    /// The board's own sensor configuration survives, and nothing else of file
    /// 7 moves.
    func testTheRunningSensorConfigurationIsKept() throws {
        for (major, platform) in [(12, 0), (14, 2)] {
            let built = sensors(150, fill: 1), running = sensors(150, fill: 2)
            XCTAssertEqual(
                try cleaned(major: major, platform: platform, oem: oemStream(major: major, built), running: running),
                try factory(major: major, platform: platform,
                            files: [(6, Self.intel), (7, oemStream(major: major, running))]), "CSME \(major)")
        }
    }

    /// Another length or another form is not put in the built one's place.
    func testASensorConfigurationOfAnotherFormIsLeftAsBuilt() throws {
        for (major, platform) in [(12, 0), (14, 2)] {
            let oem = oemStream(major: major, sensors(150, fill: 1))
            for running in [sensors(140, fill: 2), sensors(160, fill: 2), sensors(150, fill: 2, tag: 0x14), [5, 0]] {
                XCTAssertEqual(try cleaned(major: major, platform: platform, oem: oem, running: running),
                               try factory(major: major, platform: platform, files: [(6, Self.intel), (7, oem)]),
                               "CSME \(major), \(running.count) bytes")
            }
        }
    }

    func testWhatCannotBeCarriedOverIsRefused() throws {
        let factory = try factory(major: 14, platform: 2)
        XCTAssertEqual(refusal(try used(factory, major: 14, platform: 2, files: [(6, Self.intel), (9, [1])])),
                       .noOEMConfiguration)
        XCTAssertEqual(refusal(try used(factory, major: 14, platform: 2, files: [(7, Self.oem), (9, [1])])),
                       .damagedFileSystem)
        let updated = try self.factory(major: 14, platform: 2, named: nil)
        XCTAssertEqual(refusal(try used(updated, major: 14, platform: 2)), .foreignIntelConfiguration)
    }

    func testWhatIsNotWorkedOutIsRefused() throws {
        XCTAssertEqual(refusal(Data(repeating: 0xFF, count: 0x4000)), .noFileSystem)
        let later = try factory(major: 20, platform: 0x12)
        XCTAssertEqual(refusal(try used(later, major: 20, platform: 0x12)), .unsupported(major: 20))
        let variant = try factory(major: 14, platform: 5)
        XCTAssertEqual(refusal(try used(variant, major: 14, platform: 5)), .unknownVariant(major: 14))
        // UEP laid out otherwise: its checksum does not end where the rule says.
        var region = try used(try factory(major: 14, platform: 2), major: 14, platform: 2)
        region[Self.uep + 0x100] ^= 0x10
        XCTAssertEqual(refusal(region), .unknownVariant(major: 14))
    }

    /// CSME 15 and later keep no configuration in the volume, so the empty one
    /// is the factory's.
    func testANewerVolumeIsLeftEmpty() throws {
        let factory = try factory(major: 15, platform: 4, files: [])
        let used = try used(factory, major: 15, platform: 4, files: [(9, [1, 2, 3])])
        XCTAssertEqual(applied(try MERegionCleaner.clean(used, fileTable: nil), to: used), factory)
    }
}
