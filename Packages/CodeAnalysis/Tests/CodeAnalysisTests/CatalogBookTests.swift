import Foundation
import XCTest
@testable import CodeAnalysis

/// The catalogue's book (`Design/CATALOG.md`, TOOL_CONTRACTS §20.1 and
/// §20.2): devices with fields that may be unknown, firmware and instances,
/// links confirmed and proposed with their evidence, dumps and which dump a
/// module was made from; and the first schema's fixtures.
final class CatalogBookTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!

    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }
    private let person = CatalogWord(by: .agentPerson, quote: "the person: Legion 5, NM-D562", account: "mbp13",
                                     at: "2026-12-22T12:00:00Z")
    private let legion = CatalogDeviceSpec(vendor: "Lenovo", model: "Legion 5", board: "NM-D562", version: "HHCN31WW")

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

    private func refusal(_ code: String, _ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual(($0 as? CatalogRefusal)?.code, code, file: file, line: line)
        }
    }

    // MARK: - The store

    func testTheBookIsKeptInTheStore() throws {
        XCTAssertEqual(try store.catalogBook(), CatalogBook())
        let spec = legion, word = person, module = digest("A")
        try store.changeCatalog { book in _ = try book.link(module, isEC: false, to: .device(spec), word: word) }
        XCTAssertEqual(try store.catalogBook().links.count, 1)
    }

    func testACompositionIsKeptPerDumpAndWalk() throws {
        let dump = digest("bios")
        let entry = CatalogEntry(module: digest("PeiCore"), name: "PeiCore", kind: "PEI core",
                                 path: ["BIOS region", "FFSv2", "PeiCore", "PE32 image"])
        try store.writeComposition(CatalogComposition(dump: dump, profile: .uefi, walk: 1, entries: [entry]))
        XCTAssertEqual(try store.composition(of: dump, walk: 1)?.entries, [entry])
        XCTAssertNil(try store.composition(of: dump, walk: 2), "a newer walk computes it again")
    }

    func testTheFirstSchemasFixturesRead() throws {
        let book = try JSONDecoder().decode(CatalogBook.self, from: fixture("book-1"))
        XCTAssertEqual(book.schema, 1)
        XCTAssertEqual(book.devices.first?.board, "NM-D562")
        XCTAssertNil(book.devices[1].model, "a model not known")
        XCTAssertEqual(book.firmware.first?.version, "HHCN31WW")
        XCTAssertNil(book.firmware[1].version, "an instance")
        XCTAssertEqual(book.links.first?.by, .console)
        XCTAssertEqual(book.links.first?.gaveDump, book.dumps.first?.sha256)
        XCTAssertEqual(book.links[1].why, .sameBytes)
        XCTAssertFalse(book.dumps[1].bytes, "known only by the app's dump_sha256")
        XCTAssertEqual(book.made.first?.dumpProfile, .uefi)
        XCTAssertEqual(book.nextID, 5)
        let composition = try JSONDecoder().decode(CatalogComposition.self, from: fixture("composition-1"))
        XCTAssertEqual(composition.profile, .ec)
        XCTAssertEqual(composition.entries.first?.extent, 151552)
    }

    func testANewerSchemaIsRefused() throws {
        var text = try XCTUnwrap(String(data: fixture("book-1"), encoding: .utf8))
        text = text.replacingOccurrences(of: "\"schema\" : 1", with: "\"schema\" : 2")
        XCTAssertThrowsError(try JSONDecoder().decode(CatalogBook.self, from: Data(text.utf8)))
    }

    // MARK: - §20.1 cases

    /// Case 1, and case 2.
    func testALinkMakesTheDeviceAndFirmwareOnceAndAgainIsUnchanged() throws {
        var book = CatalogBook()
        let first = try book.link(digest("A"), isEC: false, to: .device(legion), word: person)
        XCTAssertNotNil(first.madeDevice)
        XCTAssertNotNil(first.madeFirmware)
        XCTAssertEqual(first.link.by, .agentPerson)
        XCTAssertEqual(first.link.quote, "the person: Legion 5, NM-D562")
        let again = try book.link(digest("A"), isEC: false, to: .device(legion), word: person)
        XCTAssertTrue(again.unchanged)
        let dump = CatalogWord(by: .agentDump, quote: "DMI product 'Legion 5' at 0.6.2")
        let second = try book.link(digest("B"), isEC: false,
                                   to: .device(CatalogDeviceSpec(vendor: "lenovo ", model: "LEGION 5", board: "nm-d562",
                                                                 version: "hhcn31ww")), word: dump)
        XCTAssertNil(second.madeDevice, "fields compared without case and spaces")
        XCTAssertEqual(second.link.firmware, first.link.firmware)
        XCTAssertEqual(second.link.by, .agentDump)
    }

    /// Case 3: a proposal confirmed by the firmware's id.
    func testAProposalIsConfirmedByTheFirmwaresId() throws {
        var book = CatalogBook()
        let device = try book.addDevice(vendor: "Lenovo", model: "Legion 5", board: "NM-D562")
        let firmware = try book.addFirmware(version: "HHCN31WW", profile: .uefi, devices: [device.id])
        book.propose(digest("A"), to: firmware.id, why: .sameBytes)
        let result = try book.link(digest("A"), isEC: false, to: .firmware(firmware.id),
                                   word: CatalogWord(by: .agentContext, quote: "note: d14 Legion 5 NM-D562"))
        XCTAssertTrue(result.link.confirmed)
        XCTAssertEqual(result.link.why, .sameBytes, "the reason is kept")
        XCTAssertEqual(book.links.count, 1)
    }

    /// Cases 4 and 5.
    func testTheRefusals() throws {
        var book = CatalogBook()
        let device = try book.addDevice(vendor: "Lenovo", model: "Legion 5", board: "NM-D562")
        let bios = try book.addFirmware(version: "1", profile: .uefi, devices: [device.id])
        let word = person
        refusal("wrong_kind") { try book.link(digest("EC"), isEC: true, to: .firmware(bios.id), word: word) }
        refusal("no_word") {
            try book.link(digest("A"), isEC: false, to: .firmware(bios.id), word: CatalogWord(by: .agentPerson, quote: " "))
        }
        refusal("no_board") {
            try book.link(digest("A"), isEC: false, to: .device(CatalogDeviceSpec(vendor: "Lenovo", model: "Legion 5")),
                          word: word)
        }
        refusal("no_board") {
            try book.link(digest("A"), isEC: false,
                          to: .device(CatalogDeviceSpec(vendor: "Lenovo", model: "Legion 5", unknown: ["board"])),
                          word: CatalogWord(by: .agentDump, quote: "DMI"))
        }
        refusal("no_firmware") { try book.link(digest("A"), isEC: false, to: .firmware("fw99"), word: word) }
        refusal("no_link") { try book.withdraw(digest("A"), from: bios.id) }
        refusal("bad_field") { try book.addDevice(model: String(repeating: "x", count: 201)) }
        refusal("bad_field") { try book.addFirmware(version: "1", profile: .uefi, devices: []) }
        refusal("in_use") { try book.removeDevice(device.id) }
    }

    /// Case 5's second half: a model not known, on the person's word; filling
    /// it in later keeps the link.
    func testAnUnknownModelIsMadeEmptyAndFilledInLater() throws {
        var book = CatalogBook()
        let word = CatalogWord(by: .agentPerson, quote: "the person: board NM-D711, model not known")
        let result = try book.link(digest("EC"), isEC: true,
                                   to: .device(CatalogDeviceSpec(vendor: "Lenovo", board: "NM-D711", unknown: ["model"])),
                                   word: word)
        let device = try XCTUnwrap(result.madeDevice)
        XCTAssertNil(book.device(device)?.model)
        try book.setDevice(device, vendor: "Lenovo", model: "Legion 7", board: "NM-D711", note: nil)
        XCTAssertEqual(book.links(of: digest("EC")).map(\.firmware), [result.link.firmware])
    }

    /// An empty field never matches: two devices whose model nobody knew stay
    /// two; only the administrator merges them, firmware and links carried.
    func testAnEmptyFieldNeverMatchesAndOnlyAMergeJoins() throws {
        var book = CatalogBook()
        let spec = CatalogDeviceSpec(vendor: "Lenovo", board: "NM-D711", unknown: ["model"])
        let word = CatalogWord(by: .agentPerson, quote: "model not known")
        let one = try book.link(digest("A"), isEC: false, to: .device(spec), word: word)
        let two = try book.link(digest("B"), isEC: false, to: .device(spec), word: word)
        let kept = try XCTUnwrap(one.madeDevice), merged = try XCTUnwrap(two.madeDevice)
        XCTAssertNotEqual(kept, merged)
        try book.mergeDevice(merged, into: kept)
        XCTAssertEqual(book.devices.count, 1)
        XCTAssertEqual(book.firmware.filter { $0.devices == [kept] }.count, 2)
        XCTAssertEqual(book.links.count, 2)
    }

    /// Case 6: one module confirmed under two devices' firmware.
    func testAModuleOnTwoBoards() throws {
        var book = CatalogBook()
        try book.link(digest("A"), isEC: false, to: .device(legion), word: person)
        try book.link(digest("A"), isEC: false,
                      to: .device(CatalogDeviceSpec(vendor: "Lenovo", model: "IdeaPad", board: "NM-D561", version: "1")),
                      word: person)
        XCTAssertEqual(book.links(of: digest("A")).filter(\.confirmed).count, 2)
    }

    /// Case 7: withdrawing the link that gave a dump takes the dump back, and
    /// the instance left with nothing goes.
    func testWithdrawingTakesBackWhatTheLinkGave() throws {
        var book = CatalogBook()
        let dump = digest("ec read")
        book.record(dump: dump, file: "nm-d711.bin")
        try book.made(digest("EC"), isEC: true, from: dump, dumpProfile: .ec)
        let spec = CatalogDeviceSpec(vendor: "Lenovo", model: "Legion 7", board: "NM-D711")
        let result = try book.link(digest("EC"), isEC: true, to: .device(spec), word: person)
        XCTAssertEqual(result.gaveDump, dump)
        XCTAssertEqual(book.dump(dump)?.firmware, result.link.firmware)
        try book.withdraw(digest("EC"), from: result.link.firmware)
        XCTAssertNil(book.dump(dump)?.firmware, "the dump is given to no firmware")
        XCTAssertNil(book.firmware(result.link.firmware), "the instance left with nothing goes")
        XCTAssertNil(try book.made(digest("EC"), isEC: true, from: dump, dumpProfile: .ec), "no proposal now")
    }

    /// Coder2 LOW-1: withdrawing the link that gave a dump takes back the
    /// proposals that dump brought, and the instance still goes.
    func testTakingADumpBackTakesItsProposals() throws {
        var book = CatalogBook()
        let dump = digest("ec read")
        book.record(dump: dump, file: nil)
        try book.made(digest("EC"), isEC: true, from: dump, dumpProfile: .ec)
        let spec = CatalogDeviceSpec(vendor: "Lenovo", model: "Legion 7", board: "NM-D711")
        let first = try book.link(digest("EC"), isEC: true, to: .device(spec), word: person)
        let proposal = try XCTUnwrap(try book.made(digest("EC 2"), isEC: true, from: dump, dumpProfile: .ec))
        XCTAssertEqual(proposal.firmware, first.link.firmware)
        try book.withdraw(digest("EC"), from: first.link.firmware)
        XCTAssertNil(book.dump(dump)?.firmware)
        XCTAssertTrue(book.links.isEmpty, "the created_from proposal went with the dump")
        XCTAssertNil(book.firmware(first.link.firmware))
    }

    /// Coder2 LOW-2: the dump stays while another confirmed link of a module
    /// from it remains, and goes back when that one is withdrawn too.
    func testTheDumpGoesBackWithTheLastConfirmedLink() throws {
        var book = CatalogBook()
        let bios = digest("bios")
        book.record(dump: bios, file: nil)
        try book.made(digest("A"), isEC: false, from: bios, dumpProfile: .uefi)
        let first = try book.link(digest("A"), isEC: false, to: .device(legion), word: person)
        try book.made(digest("B"), isEC: false, from: bios, dumpProfile: .uefi)
        try book.link(digest("B"), isEC: false, to: .firmware(first.link.firmware), word: person)
        try book.withdraw(digest("A"), from: first.link.firmware)
        XCTAssertEqual(book.dump(bios)?.firmware, first.link.firmware, "B is confirmed there")
        try book.withdraw(digest("B"), from: first.link.firmware)
        XCTAssertNil(book.dump(bios)?.firmware)
        XCTAssertNil(try book.made(digest("C"), isEC: false, from: bios, dumpProfile: .uefi))
    }

    /// Coder2 LOW-3: a module made from two dumps counts as made from both;
    /// a dump the console gave never goes back with a link.
    func testAModuleMadeFromTwoDumpsKeepsBoth() throws {
        var book = CatalogBook()
        let one = digest("bios 1"), two = digest("bios 2")
        book.record(dump: one, file: nil)
        book.record(dump: two, file: nil)
        try book.made(digest("A"), isEC: false, from: one, dumpProfile: .uefi)
        let first = try book.link(digest("A"), isEC: false, to: .device(legion), word: person)
        try book.made(digest("B"), isEC: false, from: one, dumpProfile: .uefi)
        try book.link(digest("B"), isEC: false, to: .firmware(first.link.firmware), word: person)
        try book.made(digest("B"), isEC: false, from: two, dumpProfile: .uefi)
        XCTAssertEqual(book.madeFrom(digest("B"))?.dump, two, "the newest create")
        try book.withdraw(digest("A"), from: first.link.firmware)
        XCTAssertEqual(book.dump(one)?.firmware, first.link.firmware, "B is still made from the first dump")

        let console = try book.addFirmware(version: "2", profile: .uefi, devices: book.firmware(first.link.firmware)!.devices)
        try book.give(two, to: console.id)
        try book.link(digest("B"), isEC: false, to: .firmware(console.id), word: person)
        try book.withdraw(digest("B"), from: console.id)
        XCTAssertEqual(book.dump(two)?.firmware, console.id, "the console's gift stays")
    }

    /// Case 8: two modules of one device with no version: two instances.
    func testTwoModulesWithNoVersionAreTwoInstances() throws {
        var book = CatalogBook()
        let spec = CatalogDeviceSpec(vendor: "Lenovo", model: "Legion 7", board: "NM-D711")
        let one = try book.link(digest("EC 1"), isEC: true, to: .device(spec), word: person)
        let two = try book.link(digest("EC 2"), isEC: true, to: .device(spec), word: person)
        XCTAssertNotEqual(one.link.firmware, two.link.firmware)
        XCTAssertNotNil(one.madeDevice)
        XCTAssertNil(two.madeDevice, "one device")
    }

    /// Case 9, and §20.2: the first link gives the dump; the next module made
    /// from it is proposed there; an EC module cut from a BIOS dump gives the
    /// BIOS dump to nothing.
    func testTheDumpFollowsTheFirstLink() throws {
        var book = CatalogBook()
        let bios = digest("bios")
        book.record(dump: bios, file: "SPI.bin")
        XCTAssertNil(try book.made(digest("PeiCore"), isEC: false, from: bios, dumpProfile: .uefi))
        let first = try book.link(digest("PeiCore"), isEC: false, to: .device(legion), word: person)
        XCTAssertEqual(first.gaveDump, bios)
        let next = try XCTUnwrap(try book.made(digest("DxeCore"), isEC: false, from: bios, dumpProfile: .uefi))
        XCTAssertEqual(next.firmware, first.link.firmware)
        XCTAssertFalse(next.confirmed)
        XCTAssertEqual(next.why, .createdFrom)

        var other = CatalogBook()
        other.record(dump: bios, file: "SPI.bin")
        try other.made(digest("EC"), isEC: true, from: bios, dumpProfile: .uefi)
        let ec = try other.link(digest("EC"), isEC: true, to: .device(legion), word: person)
        XCTAssertNil(ec.gaveDump)
        XCTAssertNil(other.dump(bios)?.firmware)
    }

    /// CATALOG C5: an EC image of a BIOS dump is proposed to the device's ec
    /// firmware holding that module, else to a new instance; never to one
    /// holding another EC module.
    func testAnECImageOfABIOSIsProposedToItsOwnECFirmware() throws {
        var book = CatalogBook()
        let device = try book.addDevice(vendor: "Lenovo", model: "Legion 7", board: "NM-D711")
        let bios = try book.addFirmware(version: "J2CN", profile: .uefi, devices: [device.id])
        let chipRead = try book.addFirmware(version: nil, profile: .ec, devices: [device.id])
        try book.link(digest("EC chip"), isEC: true, to: .firmware(chipRead.id), word: person)
        let dump = digest("bios dump")
        book.record(dump: dump, file: nil)
        try book.give(dump, to: bios.id)
        let copy = try XCTUnwrap(try book.made(digest("EC copy"), isEC: true, from: dump, dumpProfile: .uefi))
        XCTAssertNotEqual(copy.firmware, chipRead.id, "another EC build is another firmware")
        XCTAssertEqual(book.firmware(copy.firmware)?.profile, .ec)
        XCTAssertNil(book.firmware(copy.firmware)?.version)
        // The same module again: proposed where it already is.
        let again = try XCTUnwrap(try book.made(digest("EC copy"), isEC: true, from: dump, dumpProfile: .uefi))
        XCTAssertEqual(again.firmware, copy.firmware)
        XCTAssertEqual(book.firmware.count, 3)
    }

    /// The console: every proposal of a firmware confirmed in one action; a
    /// version filled in keeps an instance's modules.
    func testTheConsoleConfirmsAFirmwaresProposalsAtOnce() throws {
        var book = CatalogBook()
        let device = try book.addDevice(vendor: "Getac", board: "V110")
        XCTAssertNil(device.model, "a field left unknown in the console")
        let firmware = try book.addFirmware(version: nil, profile: .uefi, devices: [device.id])
        for name in ["A", "B", "C"] { book.propose(digest(name), to: firmware.id, why: .sameBytes) }
        XCTAssertEqual(try book.confirmAll(in: firmware.id, word: CatalogWord(by: .console, account: "admin")), 3)
        XCTAssertTrue(book.links.allSatisfy { $0.confirmed && $0.by == .console })
        try book.setFirmware(firmware.id, version: "R1.12", chip: nil, devices: [device.id])
        XCTAssertEqual(book.links(in: firmware.id).count, 3)
    }

    func testAnIdIsNeverGivenTwice() throws {
        var book = CatalogBook()
        let first = try book.addDevice(vendor: "A")
        try book.removeDevice(first.id)
        XCTAssertNotEqual(try book.addDevice(vendor: "A").id, first.id)
    }
}
