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
    private static let uep = 0x20000, efs = 0x22000, efsSize = 0x14000, end = 0x36000

    /// The bits a platform sets in `UEP`, and where its checksummed part ends.
    private static let uepRules: [Int: (bits: [(Int, UInt8)], end: Int)] = [
        12: ([(0xC8, 3), (0x158, 3), (0x1E8, 3)], 0x208),
        13: ([(0x7C, 3), (0x15C, 3), (0x238, 3)], 0x308),
        14: ([(0xC8, 3), (0x158, 3), (0x1E8, 3)], 0x208),
        18: ([(0x56, 0x20), (0x58, 1), (0x9C, 1)], 0x208),
        20: ([(0x28, 0x40), (0x2C, 1), (0xAA, 1)], 0x108),
    ]

    /// CSME 14.5 has a shorter table, whose bits are not known.
    private static func uepRule(major: Int, platform: Int) -> (bits: [(Int, UInt8)], end: Int)? {
        major == 14 && platform == 5 ? ([], 0x108) : uepRules[major]
    }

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
            ("FLOG", UInt32(Self.flog), 0x1000, 1), ("IVBP", UInt32(Self.ivbp), 0x800, 1),
            ("PSVN", UInt32(Self.psvn), 0x1000, 1), ("UEP", UInt32(Self.uep), 0x2000, 1),
        ] + (major >= 15 ? [("EFS", UInt32(Self.efs), UInt32(Self.efsSize), 1)] : []))
        out.append(Data(repeating: 0xFF, count: Self.end - out.count))
        out.replaceSubrange(0x2000..<0x2010, with: Data("$CPD".utf8) + Data(count: 8) + Data("FTPR".utf8))
        out.replaceSubrange(0x2100..<0x210A, with: Data("$MN2".utf8) + Data(count: 4) + Data([UInt8(major), 0]))
        if let named { out.replaceSubrange(0x2200..<0x2220, with: Digest.sha256(Data(named))) }
        out.replaceSubrange(Self.mfs..<(Self.mfs + Self.mfsSize), with: try volume(
            major: major, platform: platform, files: files ?? [(6, Self.intel), (7, Self.oem)]))
        if let rule = Self.uepRule(major: major, platform: platform) {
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
        if let rule = Self.uepRule(major: major, platform: platform) {
            for (offset, mask) in rule.bits { out[Self.uep + offset] |= mask }
            sealUEP(&out, end: rule.end)
            if !rule.bits.isEmpty { for at in (Self.uep + 0x1000)..<(Self.uep + 0x1100) { out[at] = 0x33 } }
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
        }
    }

    /// CSME 14.5: `UEP` stays as the factory left it, and a changed one is refused.
    func testCSME145IsCleanedWhileItsUEPIsTheFactorys() throws {
        let factory = try factory(major: 14, platform: 5)
        XCTAssertTrue(MERegionCleaner.isClean(factory))
        let used = try used(factory, major: 14, platform: 5)
        let outcome = try MERegionCleaner.clean(used, fileTable: nil)
        XCTAssertEqual(outcome.areas, ["MFS", "FLOG", "IVBP", "PSVN"])
        XCTAssertEqual(applied(outcome, to: used), factory)

        for region in [used, factory] {
            for at in [0x40, 0x108, 0xFFF, 0x1000, 0x1FFF] {  // under the checksum, and behind the table
                var changed = region
                changed[Self.uep + at] ^= 1
                XCTAssertFalse(MERegionCleaner.isClean(changed), "\(at)")
                XCTAssertEqual(refusal(changed), .changedUEP, "\(at)")
            }
        }
        var erased = used
        for at in Self.uep..<(Self.uep + 0x2000) { erased[at] = 0xFF }
        XCTAssertNil(refusal(erased))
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
                       .noOEMConfiguration(isDamaged: false, .unreadable))
        XCTAssertEqual(refusal(try used(factory, major: 14, platform: 2, files: [(7, Self.oem), (9, [1])])),
                       .damagedFileSystem)
        let updated = try self.factory(major: 14, platform: 2, named: nil)
        XCTAssertEqual(refusal(try used(updated, major: 14, platform: 2)), .foreignIntelConfiguration)
        // The old file's digest in a live file does not make it the firmware's.
        let digest = [UInt8](Digest.sha256(Data(Self.intel)))
        XCTAssertEqual(refusal(try used(updated, major: 14, platform: 2, files: [
            (6, Self.intel), (7, Self.oem), (9, digest),
        ])), .foreignIntelConfiguration)
    }

    /// The old file 6 a field update left: the catalogue's goes in its place,
    /// and file 7 is written for it.
    func testAnotherBuildsFile6IsReplacedFromTheCatalogue() throws {
        func stream(_ rows: [(id: Int, value: UInt8)]) -> [UInt8] {
            le(rows.count, 4) + rows.enumerated().flatMap {
                le($0.element.id, 4) + le(4 + 12 * rows.count + $0.offset, 4) + le(1, 2) + le(1, 2)
            } + rows.map(\.value)
        }
        let old = stream([(1, 1), (2, 2)]), own = stream([(1, 5), (2, 6), (3, 7)])
        let factory = try factory(major: 14, platform: 2, files: [(6, own), (7, stream([(1, 9), (2, 6), (3, 7)]))],
                                  named: own)
        let dump = try used(factory, major: 14, platform: 2, files: [(6, old), (7, stream([(1, 9), (2, 2)])), (9, [1])])
        let outcome = try MERegionCleaner.clean(dump, fileTable: nil, catalogue: [Self.intel, own])
        XCTAssertEqual(outcome.configuration, .init(isIntelReplaced: true))
        XCTAssertEqual(applied(outcome, to: dump), factory)
    }

    private struct FixtureDatabase: MEADataSource {
        func database() async throws -> MEADatabase { MEADatabase.parse(FixtureDB.csme()) }
    }

    /// With a BIOS around the region and no descriptor, the manifest found can
    /// be an update's: nothing is said.
    func testAForeignFile6IsNotToldBesideABIOS() throws {
        let region = try factory(major: 12, platform: 0)
        XCTAssertEqual(IntelConfigurations.isForeign(Self.intel, in: region), false)
        XCTAssertEqual(IntelConfigurations.isForeign([1, 2, 3], in: region), true)
        var bios = Data(repeating: 0xFF, count: 0x1000)
        bios.replaceSubrange(0x28..<0x2C, with: Data("_FVH".utf8))
        let update = try factory(major: 12, platform: 0, named: nil)
        XCTAssertNil(IntelConfigurations.isForeign(Self.intel, in: bios + update + region))
        XCTAssertNil(IntelConfigurations.isForeign(Self.intel, in: Data(repeating: 0xFF, count: 0x1000)))
    }

    /// The Configuration tab's reading: without file 7 the build's column is
    /// Intel's defaults and is said to be, and ciphertext is no value.
    func testTheAnalysisTellsThatTheOEMSettingsAreMissing() async throws {
        func read(_ files: [(index: Int, content: [UInt8])], cutsFile7: Bool = false,
                  named: [UInt8]? = nil) async throws -> FirmwareAnalysis {
            var region = try used(try factory(major: 12, platform: 0), major: 12, platform: 0, files: files)
            var params = ManifestFixture.Params()
            params.major = 12
            let manifest = ManifestFixture.manifest(params)
            region.replaceSubrange(0x2100..<(0x2100 + manifest.count), with: manifest)
            if let named { region.replaceSubrange(0x2400..<0x2420, with: Digest.sha256(Data(named))) }
            if cutsFile7 {
                // File 7 is alone in the last Data page but one; its last chunk goes.
                let table = Self.mfs + 9 * 0x2000 + MFSParser.pageHeaderSize
                region[try XCTUnwrap((table..<(table + 122)).last { region[$0] == 0 })] = 0xFF
            }
            return try await MEFirmwareAnalyzer(data: FixtureDatabase()).analyze(region: region)
        }
        let build = OEMSettingsFileTests.mapped
        let running = OEMSettingsFileTests.running([("mca/eom", [1]), ("pavp/lspcon_port", nil)])
        let whole = try await read([(6, build), (7, build)] + running)
        XCTAssertEqual(whole.version.major, 12)
        XCTAssertEqual(whole.isOEMConfigurationMissing, false)
        let bare = try await read([(6, build)] + running)
        XCTAssertEqual(bare.isOEMConfigurationMissing, true)
        XCTAssertEqual(whole.isIntelConfigurationForeign, true)
        let own = try await read([(6, build), (7, build)] + running, named: build)
        XCTAssertEqual(own.isIntelConfigurationForeign, false)
        // A file 7 without a record, or cut short, is not the OEM's settings.
        let empty = try await read([(6, build), (7, [0, 0, 0, 0])] + running)
        XCTAssertEqual(empty.isOEMConfigurationMissing, true)
        let cut = try await read([(6, build), (7, build)] + running, cutsFile7: true)
        XCTAssertEqual(cut.isOEMConfigurationMissing, true)
        for analysis in [whole, bare, empty, cut] {
            let port = try XCTUnwrap(analysis.configuration?.first { $0.path == "/home/pavp/lspcon_port" })
            XCTAssertEqual(port.mfs?.isEncrypted, true)
            XCTAssertEqual(port.mfs?.settings, [])
            XCTAssertEqual(port.mfs?.size, 2)
            XCTAssertEqual(port.fitc?.settings.first?.number, 0)
            let eom = try XCTUnwrap(analysis.configuration?.first { $0.path == "/home/mca/eom" })
            XCTAssertNil(eom.mfs?.isEncrypted)
            XCTAssertEqual(eom.mfs?.settings.first?.number, 1)
        }
    }

    func testAMissingFile7IsMadeFromTheRunningFiles() throws {
        let intel = OEMSettingsFileTests.intel(1)
        let factory = try factory(major: 12, platform: 0, files: [(6, intel), (7, OEMSettingsFileTests.intel(5))],
                                  named: intel)
        let dump = try used(factory, major: 12, platform: 0, files: [(6, intel)]
            + OEMSettingsFileTests.running([("a/x", [5]), ("pavp/hdcp_ports", nil)]))
        let outcome = try MERegionCleaner.clean(dump, fileTable: nil)
        XCTAssertEqual(outcome.configuration, .init(isOEMRebuilt: true, unread: ["home/pavp/hdcp_ports"]))
        XCTAssertEqual(applied(outcome, to: dump), factory)
        let poor = try used(factory, major: 12, platform: 0, files: [(6, intel)]
            + OEMSettingsFileTests.running([("pavp/hdcp_ports", nil)]))
        XCTAssertEqual(refusal(poor), .noOEMConfiguration(isDamaged: false, .missing(["home/a/x"])))
        let homeless = try used(factory, major: 12, platform: 0, files: [(6, intel), (9, [1])])
        XCTAssertEqual(refusal(homeless), .noOEMConfiguration(isDamaged: false, .unreadable))
    }

    // MARK: - A file the reader gives

    private func unfit(_ region: Data, _ file: Data) -> OEMSettingsSource.Unfit? {
        do { _ = try MERegionCleaner.clean(region, fileTable: nil, source: OEMSettingsSource(file)); return nil } catch {
            return error as? OEMSettingsSource.Unfit
        }
    }

    /// Only what the running files do not tell comes from the file.
    func testTheEncryptedSettingsComeFromTheGivenFile() throws {
        let intel = OEMSettingsFileTests.intel(1)
        let dump = try used(try factory(major: 12, platform: 0, files: [(6, intel)], named: intel), major: 12, platform: 0,
                            files: [(6, intel)] + OEMSettingsFileTests.running([("a/x", [5]), ("pavp/hdcp_ports", nil)]))
        let vendor = try factory(major: 12, platform: 0, files: [(6, intel), (7, OEMSettingsFileTests.intel(8, port: 3))],
                                 named: intel)
        var descriptor = Data(repeating: 0xFF, count: 0x1000)
        descriptor.replaceSubrange(0x10..<0x18, with: [0x5A, 0xA5, 0xF0, 0x0F, 3, 0, 4, 0])
        descriptor.replaceSubrange(0x48..<0x4C, with: [1, 0, UInt8(Self.end / 0x1000), 0])
        let image = descriptor + vendor
        for file in [vendor, image, Data(repeating: 0, count: 0x800) + image] {
            let outcome = try MERegionCleaner.clean(dump, fileTable: nil, source: OEMSettingsSource(file))
            XCTAssertEqual(outcome.configuration, .init(isOEMRebuilt: true, source: .init(settings: ["home/pavp/hdcp_ports"])))
            XCTAssertEqual(applied(outcome, to: dump), try factory(
                major: 12, platform: 0, files: [(6, intel), (7, OEMSettingsFileTests.intel(5, port: 3))], named: intel))
        }
    }

    func testAllSettingsComeFromTheGivenFileWhereNoneCanBeRead() throws {
        for (major, platform) in [(12, 0), (14, 2)] {
            let intel = major == 12 ? OEMSettingsFileTests.intel(1) : oemStream(major: 14, [7])
            let oem = major == 12 ? OEMSettingsFileTests.intel(8, port: 3) : oemStream(major: 14, [8])
            let vendor = try factory(major: major, platform: platform, files: [(6, intel), (7, oem)], named: intel)
            let dump = try used(vendor, major: major, platform: platform, files: [(6, intel), (9, [1])])
            let outcome = try MERegionCleaner.clean(dump, fileTable: nil, source: OEMSettingsSource(vendor))
            XCTAssertEqual(outcome.configuration, .init(source: .init(isOEMTaken: true)))
            XCTAssertEqual(applied(outcome, to: dump), vendor)
        }
    }

    func testAGivenFileThatIsOfNoUseIsRefused() throws {
        let intel = OEMSettingsFileTests.intel(1)
        let dump = try used(try factory(major: 12, platform: 0, files: [(6, intel)], named: intel), major: 12, platform: 0,
                            files: [(6, intel)] + OEMSettingsFileTests.running([("a/x", [5]), ("pavp/hdcp_ports", nil)]))
        XCTAssertEqual(unfit(dump, try factory(major: 12, platform: 0, files: [(6, intel)])), .noSettings(isStock: true))
        XCTAssertEqual(unfit(dump, dump), .noSettings(isStock: false))
        XCTAssertEqual(unfit(dump, try factory(major: 11, platform: 0, files: [(6, intel), (7, intel)])), .otherGeneration)
        XCTAssertEqual(unfit(dump, try factory(major: 12, platform: 0)), .damaged, "files 6 and 7 are no lists")
        XCTAssertEqual(unfit(dump, Data(repeating: 0xFF, count: 0x4000)), .noRegion)
        XCTAssertEqual(unfit(dump, Data(count: 8) + Data("_AMIPFAT".utf8) + Data(count: 0x4000)), .biosGuard)
    }

    /// As on 11 and 12: what the running files do not tell comes from the source.
    func testALostFile7OfANumberedVolumeIsMadeAgain() throws {
        func file(_ pins: UInt8, _ port: UInt8) -> [UInt8] {
            OEMSettingsFileTests.numbered([(0x1001_0000, [pins]), (0x1007_0000, [port])])
        }
        let intel = file(1, 1), tail = [UInt8](repeating: 0x77, count: 0x28)
        let factory = try factory(major: 14, platform: 2, files: [(6, intel), (7, file(9, 1))], named: intel)
        let dump = try used(factory, major: 14, platform: 2, files: [(6, intel), (20, [9] + tail), (30, [5, 5] + tail)])
        let outcome = try MERegionCleaner.clean(dump, fileTable: nil)
        XCTAssertEqual(applied(outcome, to: dump), factory)
        XCTAssertEqual(outcome.configuration, .init(isOEMRebuilt: true, unread: ["home/pavp/hdcp_ports"]))

        let vendor = try self.factory(major: 14, platform: 2, files: [(6, intel), (7, file(4, 3))], named: intel)
        let joined = try MERegionCleaner.clean(dump, fileTable: nil, source: OEMSettingsSource(vendor))
        XCTAssertEqual(applied(joined, to: dump),
                       try self.factory(major: 14, platform: 2, files: [(6, intel), (7, file(9, 3))], named: intel))
        XCTAssertEqual(joined.configuration.source?.settings, ["home/pavp/hdcp_ports"])
    }

    /// The place of a descriptor is searched for, but not without end.
    func testAFileOfSignaturesIsNotSearchedToItsEnd() {
        let signatures = Data([0x5A, 0xA5, 0xF0, 0x0F] * 0x20_0000)
        var descriptors = Data(repeating: 0xFF, count: 0x1000)
        descriptors.replaceSubrange(0x10..<0x18, with: [0x5A, 0xA5, 0xF0, 0x0F, 3, 0, 4, 0])
        descriptors.replaceSubrange(0x48..<0x4C, with: [1, 0, 2, 0])
        let start = Date()
        for file in [signatures, Data([UInt8](descriptors) * 0x800)] {
            XCTAssertThrowsError(try OEMSettingsSource(file)) {
                XCTAssertEqual($0 as? OEMSettingsSource.Unfit, .noRegion)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 30, "8 MB each")
    }

    func testAFileWithABIOSAndNoDescriptorIsRefused() throws {
        let intel = OEMSettingsFileTests.intel(1)
        var file = try factory(major: 12, platform: 0, files: [(6, intel), (7, intel)], named: intel)
        file.append(Data(repeating: 0xFF, count: 0x2000))
        file.replaceSubrange((file.count - 0x2000 + 0x28)..<(file.count - 0x2000 + 0x2C), with: Data("_FVH".utf8))
        XCTAssertThrowsError(try OEMSettingsSource(file)) {
            XCTAssertEqual($0 as? OEMSettingsSource.Unfit, .unknownBounds)
        }
    }

    /// Corporate has far more settings than Consumer.
    func testSettingsOfAnotherVariantAreRefused() throws {
        let consumer = OEMSettingsFileTests.intel(1)
        let corporate = OEMSettingsFileTests.otherVariant
        let dump = try used(try factory(major: 12, platform: 0, files: [(6, consumer)], named: consumer), major: 12,
                            platform: 0, files: [(6, consumer)]
                                + OEMSettingsFileTests.running([("a/x", [5]), ("pavp/hdcp_ports", nil)]))
        XCTAssertEqual(unfit(dump, try factory(major: 12, platform: 0, files: [(6, corporate), (7, corporate)])),
                       .otherVariant)
    }

    /// A stock region gives file 6, and only one of the same build has it.
    func testFile6ComesFromAStockRegionOfTheSameBuild() throws {
        func region(_ intel: [UInt8]) throws -> Data {
            try factory(major: 12, platform: 0, files: [(6, intel)], named: intel)
        }
        let old = OEMSettingsFileTests.intel(1), own = OEMSettingsFileTests.intel(2)
        let vendor = try factory(major: 12, platform: 0, files: [(6, own), (7, OEMSettingsFileTests.intel(9))], named: own)
        let dump = try used(vendor, major: 12, platform: 0, files: [(6, old), (7, OEMSettingsFileTests.intel(9)), (9, [1])])
        XCTAssertEqual(refusal(dump), .foreignIntelConfiguration)
        XCTAssertThrowsError(try MERegionCleaner.clean(dump, fileTable: nil, intelSource: OEMSettingsSource(region(old)))) {
            XCTAssertEqual($0 as? OEMSettingsSource.Unfit, .otherBuild)
        }
        let outcome = try MERegionCleaner.clean(dump, fileTable: nil, intelSource: OEMSettingsSource(region(own)))
        XCTAssertEqual(outcome.configuration, .init(isIntelReplaced: true, source: .init(isIntelTaken: true)))
        XCTAssertEqual(applied(outcome, to: dump), vendor)
        // Another board's file 7 does not come along unasked.
        let bare = try used(vendor, major: 12, platform: 0, files: [(6, old)]
            + OEMSettingsFileTests.running([("a/x", [5]), ("pavp/hdcp_ports", nil)]))
        let other = try OEMSettingsSource(factory(major: 12, platform: 0, files: [
            (6, own), (7, OEMSettingsFileTests.intel(8, port: 3))], named: own))
        let alone = try MERegionCleaner.clean(bare, fileTable: nil, intelSource: other).configuration
        XCTAssertEqual(alone.source, .init(isIntelTaken: true))
        XCTAssertEqual(alone.unread, ["home/pavp/hdcp_ports"])
        let both = try MERegionCleaner.clean(bare, fileTable: nil, source: other, intelSource: other).configuration
        XCTAssertEqual(both.source, .init(isIntelTaken: true, settings: ["home/pavp/hdcp_ports"]))
        XCTAssertEqual(both.unread, [])
    }

    func testWhatIsNotWorkedOutIsRefused() throws {
        XCTAssertEqual(refusal(Data(repeating: 0xFF, count: 0x4000)), .noFileSystem)
        let later = try factory(major: 21, platform: 0x12)
        XCTAssertEqual(refusal(try used(later, major: 21, platform: 0x12)), .unsupported(major: 21))
        let variant = try factory(major: 14, platform: 6)
        XCTAssertEqual(refusal(try used(variant, major: 14, platform: 6)), .unknownVariant(major: 14))
        // UEP laid out otherwise: its checksum does not end where the rule says.
        var region = try used(try factory(major: 14, platform: 2), major: 14, platform: 2)
        region[Self.uep + 0x100] ^= 0x10
        XCTAssertEqual(refusal(region), .unknownVariant(major: 14))
    }

    // MARK: - A damaged partition table

    /// Row `index` of the table with other values: 1 is MFS, 2 FLOG, 4 PSVN,
    /// 5 UEP, 6 EFS.
    private func patched(_ region: Data, row index: Int, offset: Int? = nil, size: Int? = nil) throws -> Data {
        var out = region
        let entry = try XCTUnwrap(FPTParser.findAnchor(in: region)) + 0x20 * (index + 1)
        if let offset { out.replaceSubrange((entry + 8)..<(entry + 12), with: le(offset, 4)) }
        if let size { out.replaceSubrange((entry + 12)..<(entry + 16), with: le(size, 4)) }
        return out
    }

    /// A larger MFS would lay the new volume over what follows it; one of
    /// megabytes would run a chunk's index past 16 bits.
    func testAnMFSSizeTheVolumeDoesNotDeclareIsRefused() throws {
        let region = try used(try factory(major: 14, platform: 2), major: 14, platform: 2)
            + Data(repeating: 0xFF, count: 0x600000)
        for size in [0x1A000, 0x40000, 0x600000] {
            XCTAssertEqual(refusal(try patched(region, row: 1, size: size)), .damagedPartitionTable,
                           String(size, radix: 16))
        }
    }

    func testTheBuilderRefusesAVolumeItsIndexesCannotAddress() {
        let model = MFSVolumeInfo(
            pageSize: 0x2000, systemPageCount: 1, dataPageCount: 10, volumeSignatureValid: true,
            volumeSize: 0, computedVolumeSize: 0, fileRecordCount: 512, usedFileCount: 0, ftblDictionary: 0x0A,
            ftblPlatform: 2, ftblReserved: 0, usesFTBL: true, files: [], fileChainsIntact: true)
        XCTAssertNil(MFSBuilder.volume(size: 0x600000, like: model, files: [(6, [1])], major: 14))
    }

    /// An area over the code, over the table, over another area, or past the end.
    func testAnAreaOverAnythingElseIsRefused() throws {
        let region = try used(try factory(major: 12, platform: 0), major: 12, platform: 0)
        for (offset, size) in [(0x2000, 0x1000), (0x1800, 0x1000), (0, 0x1000), (Self.mfs, 0x1000),
                               (Self.ivbp - 0x800, 0x1000), (Self.end - 0x800, 0x1000), (Self.flog, 0x10_0000)] {
            let refused = refusal(try patched(region, row: 2, offset: offset, size: size))
            // At offset 0 the row says that there is no such partition.
            XCTAssertEqual(refused, offset == 0 ? nil : .damagedPartitionTable, String(offset, radix: 16))
        }
    }

    /// The marks of CSME 11 lie before PSVN, outside every partition.
    func testMarksInsideAPartitionAreRefused() throws {
        let region = try used(try factory(major: 11, platform: 0), major: 11, platform: 0)
        XCTAssertEqual(refusal(try patched(region, row: 3, size: 0x1000)), .damagedPartitionTable)
    }

    /// The table of a CSME 11 build has DLMP reach 0x1000 bytes into MFS.
    func testTheDLMPOfCSME11IsNotADamagedTable() throws {
        let region = try used(try factory(major: 11, platform: 0), major: 11, platform: 0)
        let entry = try XCTUnwrap(FPTParser.findAnchor(in: region)) + 0x20
        func named(_ name: String, offset: Int, size: Int) throws -> Data {
            var out = try patched(region, row: 0, offset: offset, size: size)
            out.replaceSubrange(entry..<(entry + 4), with: Data(name.utf8))
            return out
        }
        XCTAssertNil(refusal(try named("DLMP", offset: Self.mfs - 0x2000, size: 0x3000)))
        XCTAssertEqual(refusal(try named("DLMP", offset: Self.mfs - 0x2000, size: 0x4000)), .damagedPartitionTable)
        XCTAssertEqual(refusal(try named("FTPR", offset: Self.mfs - 0x2000, size: 0x3000)), .damagedPartitionTable)
    }

    /// A descriptor names the ME region: an area outside it is the BIOS's.
    func testAnAreaOutsideTheDescriptorsRegionIsRefused() throws {
        var page = Data(repeating: 0xFF, count: 0x1000)
        page.replaceSubrange(0x10..<0x18, with: [0x5A, 0xA5, 0xF0, 0x0F, 3, 0, 4, 0])
        let region = try used(try factory(major: 14, platform: 2), major: 14, platform: 2)
        let last = Self.end / 0x1000
        page.replaceSubrange(0x48..<0x4C, with: [1, 0, UInt8(last), 0])
        let image = page + region + Data(repeating: 0x5A, count: 0x10000)
        XCTAssertNil(refusal(image))
        XCTAssertEqual(refusal(try patched(image, row: 2, offset: Self.end + 0x4000)), .damagedPartitionTable)
    }

    func testABIOSWithoutADescriptorIsRefused() throws {
        let region = try used(try factory(major: 14, platform: 2), major: 14, platform: 2)
        var bios = Data(repeating: 0xFF, count: 0x2000)
        bios.replaceSubrange(0x28..<0x2C, with: Data("_FVH".utf8))
        XCTAssertEqual(refusal(region + bios), .unknownBounds)
    }

    /// What cannot be reset is not left behind in silence.
    func testAnAreaThatCannotBeResetIsRefused() throws {
        let region = try used(try factory(major: 14, platform: 2), major: 14, platform: 2)
        XCTAssertEqual(refusal(try patched(region, row: 5, size: 0x1000)), .unknownVariant(major: 14))
        var untagged = region
        untagged[Self.uep] = 0
        XCTAssertEqual(refusal(untagged), .unknownVariant(major: 14))
        let newer = try used(try factory(major: 15, platform: 4, files: []), major: 15, platform: 4, files: [(9, [1])])
        XCTAssertEqual(refusal(try patched(newer, row: 6, offset: 0)), .damagedPartitionTable, "no EFS")
        XCTAssertEqual(refusal(try patched(newer, row: 6, size: 0x20_0000)), .damagedPartitionTable)
        XCTAssertEqual(refusal(newer), .damagedEFS, "an EFS without a volume")
    }

    /// A tool that erased the second half of `UEP` and left the platform's bits.
    func testAPlatformsBitsAloneMakeARegionUsed() throws {
        let factory = try factory(major: 14, platform: 2)
        var region = factory
        region[Self.uep + 0xC8] |= 1
        sealUEP(&region, end: 0x208)
        XCTAssertFalse(MERegionCleaner.isClean(region))
        let outcome = try MERegionCleaner.clean(region, fileTable: nil)
        XCTAssertEqual(outcome.areas, ["UEP"])
        XCTAssertEqual(applied(outcome, to: region), factory)
    }

    /// What cannot be judged is not called clean.
    func testADamagedEFSAndASealThatDoesNotHoldAreNotClean() throws {
        XCTAssertEqual(refusal(try factory(major: 15, platform: 4, files: [])), .damagedEFS)
        var region = try factory(major: 14, platform: 2)
        region[Self.uep + 0xC8] |= 1
        XCTAssertFalse(MERegionCleaner.isClean(region))
        XCTAssertEqual(refusal(region), .unknownVariant(major: 14))
    }

    func testPSVNAndTheMarksMakeARegionUsed() throws {
        var region = try factory(major: 12, platform: 0)
        region[Self.psvn] = 0
        XCTAssertFalse(MERegionCleaner.isClean(region))
        region = try factory(major: 11, platform: 0)
        region[Self.psvn - 0x7D] = 0
        XCTAssertFalse(MERegionCleaner.isClean(region))
    }

    // MARK: - CSME 15 and later

    /// A region of 18 or later whose EFS volume has `efs` in it, or a platform's
    /// `UEP` bits, `FLOG` and the rest as well.
    private func region18(efs: Data, used isUsed: Bool, major: Int = 18) throws -> Data {
        var out = try factory(major: major, platform: 0x12, files: [])
        if isUsed { out = try used(out, major: major, platform: 0x12, files: [(9, [1, 2, 3])]) }
        out.replaceSubrange(Self.efs..., with: efs + Data(repeating: 0xFF, count: Self.efsSize - efs.count))
        return out
    }

    /// The volume of 18 loses its files and its history, `UEP` the platform's
    /// bits, and the result is what cleaning takes for a factory's.
    func testAUsed18LosesItsEFSFiles() throws {
        let region = try region18(efs: EFSTests.csme18Volume(written: [(0x3878, 60)], revision: 9), used: true)
        let outcome = try MERegionCleaner.clean(region, fileTable: nil)
        XCTAssertEqual(outcome.areas, ["MFS", "FLOG", "IVBP", "PSVN", "UEP", "EFS"])
        let clean = applied(outcome, to: region)
        XCTAssertTrue(MERegionCleaner.isClean(clean))
        XCTAssertEqual(clean[..<Self.efs], try factory(major: 18, platform: 0x12, files: [])[..<Self.efs])
        XCTAssertNil(clean[Self.efs...].range(of: Data(repeating: 0x5A, count: 8)))
        let volume = try XCTUnwrap(EFSParser.parse(in: clean, offset: Self.efs, size: Self.efsSize,
                                                   absoluteOffset: 0, mfsDictionary: 0x0B))
        XCTAssertEqual(volume.revision, 1)
        XCTAssertTrue(volume.systemHeaderCRCValid && volume.indexesCRCValid)
    }

    /// 20 has bits of its own in `UEP`, and every place a factory volume marks:
    /// Intel's table with the ones it does not list.
    func testAUsed20ReturnsToTheFactoryState() throws {
        let region = try region18(efs: EFSTests.csme18Volume(written: [(0x3878, 60)], revision: 9), used: true, major: 20)
        let outcome = try MERegionCleaner.clean(region, fileTable: nil)
        XCTAssertEqual(outcome.major, 20)
        XCTAssertEqual(outcome.areas, ["MFS", "FLOG", "IVBP", "PSVN", "UEP", "EFS"])
        let clean = applied(outcome, to: region)
        XCTAssertTrue(MERegionCleaner.isClean(clean))
        XCTAssertEqual(clean[..<Self.efs], try factory(major: 20, platform: 0x12, files: [])[..<Self.efs])
        let area = [UInt8](EFSParser.dataArea(in: clean, offset: Self.efs, size: Self.efsSize,
                                              order: (0..<18).map { UInt8($0) }))
        for place in [0x3878, 0x3EF8, 0x3F7C, 0x3F84, 0x6FCA, 0x73F6, 0x7796, 0x780A, 0x78E2, 0x7B99, 0x7BD5] {
            XCTAssertEqual(Array(area[place..<(place + 2)]), [0xFF, 0xFF])
            XCTAssertNotEqual(Array(area[(place + 2)..<(place + 4)]), [0xFF, 0xFF], String(place, radix: 16))
        }
    }

    /// The places were read from factory images of dictionaries 0A and 0B. In
    /// another one they can lie inside a file, so its volume is left alone.
    func testAnEFSOfADictionaryNoFactoryImageHasIsRefused() throws {
        for major in [18, 19, 20] {
            for dictionary: UInt16 in [0x0A, 0x0B] {
                let region = try region18(efs: EFSTests.csme18Volume(revision: 9, dictionary: dictionary), used: false, major: major)
                XCTAssertNil(refusal(region), "CSME \(major), \(dictionary)")
            }
            for dictionary: UInt16 in [0x0C, 0x0F, 0x1E] {
                let region = try region18(efs: EFSTests.csme18Volume(revision: 9, dictionary: dictionary), used: false, major: major)
                XCTAssertEqual(refusal(region), .unknownVariant(major: major), "CSME \(major), \(dictionary)")
            }
        }
    }

    /// An EFS volume that was written again since the factory, beside an empty MFS.
    func testAnEFSOfALaterRevisionMakesARegionUsed() throws {
        XCTAssertTrue(MERegionCleaner.isClean(try region18(efs: EFSTests.csme18Volume(), used: false)))
        XCTAssertFalse(MERegionCleaner.isClean(try region18(efs: EFSTests.csme18Volume(revision: 2), used: false)))
    }
}

private func * (bytes: [UInt8], count: Int) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count * count)
    for _ in 0..<count { out += bytes }
    return out
}
