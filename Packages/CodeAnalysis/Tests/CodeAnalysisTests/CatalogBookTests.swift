import Foundation
import XCTest
@testable import CodeAnalysis

/// The catalogue's records (`Design/CATALOG.md`, step 2): devices, firmware
/// given dumps by the administrator, dumps with no firmware or no device, the
/// server's proposals, compositions; and the first schema's fixtures, which
/// are never rewritten.
final class CatalogBookTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private let bios = SHA256Digest(data: Data("NM-D562 BIOS working".utf8))
    private let biosOrig = SHA256Digest(data: Data("NM-D562 BIOS orig".utf8))
    private let ec = SHA256Digest(data: Data("NM-D562 EC cut".utf8))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatalogBookTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/catalog/\(name)", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testAnEmptyStoreHasAnEmptyBook() throws {
        XCTAssertEqual(try store.catalogBook(), CatalogBook())
        XCTAssertNil(try store.composition(of: bios, walk: 1))
    }

    func testADeviceAFirmwareAndTheirDumps() throws {
        let made = try store.changeCatalog { book -> CatalogFirmware in
            let device = try book.addDevice(vendor: "Lenovo", model: " Legion 5 15ACH6H ", board: "NM-D562")
            book.record(dump: bios, file: "SPI_EF6018_128Mbit.working.DMI.bin")
            return try book.addFirmware(for: bios, version: "HHCN31WW", profile: .uefi, chip: nil, devices: [device.id])
        }
        let book = try store.catalogBook()
        XCTAssertEqual(book.devices.map(\.model), ["Legion 5 15ACH6H"])
        XCTAssertEqual(book.firmware(made.id)?.version, "HHCN31WW")
        XCTAssertEqual(book.dumps(of: made.id).map(\.sha256), [bios])
        XCTAssertEqual(book.dump(bios)?.file, "SPI_EF6018_128Mbit.working.DMI.bin")
    }

    func testEqualVersionsNeverMergeOnlyAGiftDoes() throws {
        try store.changeCatalog { book in
            let device = try book.addDevice(vendor: "Lenovo", model: "Legion 5 15ACH6H")
            book.record(dump: bios, file: "working.bin")
            book.record(dump: biosOrig, file: "orig.bin")
            let first = try book.addFirmware(for: bios, version: "HHCN31WW", profile: .uefi, chip: nil,
                                             devices: [device.id])
            let second = try book.addFirmware(for: biosOrig, version: "HHCN31WW", profile: .uefi, chip: nil,
                                              devices: [device.id])
            XCTAssertNotEqual(first.id, second.id)
            XCTAssertEqual(book.firmware.count, 2)
            // Given to the first, the second firmware has no dump left and goes.
            try book.give(biosOrig, to: first.id)
            XCTAssertEqual(book.firmware.map(\.id), [first.id])
            XCTAssertEqual(Set(book.dumps(of: first.id).map(\.sha256)), [bios, biosOrig])
        }
    }

    func testADumpWithNoFirmwareStandsUnderItsDevicesOrNone() throws {
        try store.changeCatalog { book in
            let device = try book.addDevice(vendor: "Getac", model: "V110")
            book.record(dump: bios, file: "Getac.bin")
            XCTAssertEqual(book.dump(bios)?.devices, [], "Device not set")
            try book.setDevices([device.id], of: bios)
            XCTAssertEqual(book.dump(bios)?.devices, [device.id], "version not set, under the device")
            let made = try book.addFirmware(for: bios, version: nil, profile: .uefi, chip: nil, devices: [device.id])
            XCTAssertEqual(book.dump(bios)?.devices, [])
            try book.release(bios)
            XCTAssertNil(book.firmware(made.id), "a firmware with no dump goes")
            XCTAssertEqual(book.dump(bios)?.devices, [device.id])
        }
    }

    func testARecordedDumpKeepsWhatWasWritten() throws {
        try store.changeCatalog { book in
            book.record(dump: bios, file: nil)
            book.record(dump: bios, file: "late.bin")
            book.record(dump: bios, file: "other.bin")
            XCTAssertEqual(book.dumps.count, 1)
            XCTAssertEqual(book.dump(bios)?.file, "late.bin")
            book.propose(CatalogProposal(profile: .uefi, version: "1.05"), for: bios)
            XCTAssertNil(book.dump(bios)?.firmware, "a proposal sets nothing")
        }
    }

    func testRefusals() throws {
        try store.changeCatalog { book in
            XCTAssertThrowsError(try book.addDevice(vendor: " ", model: "X"))
            XCTAssertThrowsError(try book.addDevice(vendor: "V", model: String(repeating: "m", count: 201)))
            let device = try book.addDevice(vendor: "Lenovo", model: "Legion 7 16ARHA7")
            book.record(dump: ec, file: "ec.bin")
            XCTAssertThrowsError(try book.addFirmware(for: bios, version: nil, profile: .ec, chip: nil, devices: []))
            XCTAssertThrowsError(try book.addFirmware(for: ec, version: nil, profile: .ec, chip: nil,
                                                      devices: ["dev99"]))
            XCTAssertThrowsError(try book.addFirmware(for: ec, version: nil, profile: .ec, chip: nil,
                                                      devices: [device.id, device.id]))
            let made = try book.addFirmware(for: ec, version: nil, profile: .ec, chip: "IT5507E", devices: [device.id])
            XCTAssertThrowsError(try book.addFirmware(for: ec, version: nil, profile: .ec, chip: nil, devices: []))
            XCTAssertThrowsError(try book.removeDevice(device.id), "the firmware still names it")
            XCTAssertThrowsError(try book.give(ec, to: "fw99"))
            try book.release(ec)
            XCTAssertNil(book.firmware(made.id))
            try book.setDevices([], of: ec)
            try book.removeDevice(device.id)
        }
    }

    func testAnIdIsNeverGivenTwice() throws {
        try store.changeCatalog { book in
            let first = try book.addDevice(vendor: "A", model: "1")
            try book.removeDevice(first.id)
            let second = try book.addDevice(vendor: "A", model: "1")
            XCTAssertNotEqual(first.id, second.id)
        }
    }

    func testACompositionIsKeptPerDumpAndWalk() throws {
        let entry = CatalogEntry(module: SHA256Digest(data: Data("PeiCore".utf8)), name: "PeiCore", kind: "PEI core",
                                 path: ["BIOS region", "FFSv2", "PeiCore", "PE32 image"], guid: "52C05B14-0B98-496C-BC3B-04B50211D680")
        try store.writeComposition(CatalogComposition(dump: bios, profile: .uefi, walk: 1, entries: [entry]))
        XCTAssertEqual(try store.composition(of: bios, walk: 1)?.entries, [entry])
        XCTAssertNil(try store.composition(of: bios, walk: 2), "a newer walk computes it again")
    }

    func testTheFirstSchemasFixturesRead() throws {
        let book = try JSONDecoder().decode(CatalogBook.self, from: fixture("book-1"))
        XCTAssertEqual(book.schema, 1)
        XCTAssertEqual(book.devices.first?.board, "NM-D562")
        XCTAssertEqual(book.firmware.first?.version, "HHCN31WW")
        XCTAssertEqual(book.dumps.count, 2)
        XCTAssertEqual(book.dumps[0].proposal?.cuts.first?.offset, 0x21000)
        XCTAssertEqual(book.dumps[1].cut?.size, 0x30000)
        XCTAssertEqual(book.nextID, 3)
        let composition = try JSONDecoder().decode(CatalogComposition.self, from: fixture("composition-1"))
        XCTAssertEqual(composition.profile, .ec)
        XCTAssertEqual(composition.entries.first?.extent, 151552)
    }

    func testANewerSchemaIsRefused() throws {
        var text = try XCTUnwrap(String(data: fixture("book-1"), encoding: .utf8))
        text = text.replacingOccurrences(of: "\"schema\" : 1", with: "\"schema\" : 2")
        XCTAssertThrowsError(try JSONDecoder().decode(CatalogBook.self, from: Data(text.utf8)))
    }

    /// A firmware whose version is not set holds one dump: "version not set",
    /// one per dump (CATALOG C3); a dump joins a firmware by its version (C4).
    func testAFirmwareWithNoVersionHoldsOneDump() throws {
        var book = CatalogBook()
        let one = SHA256Digest(data: Data("one".utf8)), two = SHA256Digest(data: Data("two".utf8))
        book.record(dump: one, file: "one.bin")
        book.record(dump: two, file: "two.bin")
        let firmware = try book.addFirmware(for: one, version: nil, profile: .uefi, chip: nil, devices: [])
        XCTAssertThrowsError(try book.give(two, to: firmware.id))
        try book.setFirmware(firmware.id, version: "1.20", profile: .uefi, chip: nil, devices: [])
        try book.give(two, to: firmware.id)
        XCTAssertEqual(book.dumps(of: firmware.id).count, 2)
        XCTAssertThrowsError(try book.setFirmware(firmware.id, version: nil, profile: .uefi, chip: nil, devices: []),
                             "a version two dumps share cannot be cleared")
    }
}
