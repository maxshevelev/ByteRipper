import Foundation
import XCTest
@testable import CodeAnalysis

/// The catalogue's book (`Design/CATALOG.md` C2–C6, TOOL_CONTRACTS §20.1 and
/// §20.2): dumps with descriptions, ties and compositions, sources, devices of
/// a required board, firmware and instances; and the first schema's fixture.
/// A link rests on its sources: `firmware(of:)` is where a module stands.
final class CatalogBookTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!

    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }
    private let admin = CatalogWord(by: .console, account: "maxim/Admins iMac", at: "2026-12-22T12:00:00Z")
    private let person = CatalogWord(by: .agentPerson, quote: "the person: Legion 5, NM-D562", account: "mbp13",
                                     at: "2026-12-22T12:00:00Z")
    private let fromDMI = CatalogWord(by: .agentDump, quote: "SMBIOS type 1 at 0x7F3000: Legion 5", account: "mbp13")
    private let legion = CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: "Legion 5", version: "HHCN31WW")

    private func bios(_ version: String?) -> CatalogDescription {
        CatalogDescription(board: "NM-D562", vendor: "Lenovo", model: "Legion 5", version: version, profile: .uefi)
    }

    private func chipRead(_ version: String? = nil) -> CatalogDescription {
        CatalogDescription(board: "NM-D562", vendor: "Lenovo", model: "Legion 5", version: version, profile: .ec)
    }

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

    /// A book with a dump described by the administrator.
    private func described(_ dump: SHA256Digest, _ description: CatalogDescription) throws -> CatalogBook {
        var book = CatalogBook()
        book.record(dump: dump, file: "SPI.bin")
        try book.describe(dump: dump, description, word: admin)
        return book
    }

    // MARK: - The store and the schema

    func testTheBookIsKeptInTheStore() throws {
        XCTAssertEqual(try store.catalogBook(), CatalogBook())
        let module = digest("A"), dump = digest("bios")
        try store.changeCatalog { book in book.made(module, isEC: false, from: dump, cut: false) }
        XCTAssertEqual(try store.catalogBook().sources.count, 1)
    }

    /// C2: a module's boards are known before it is published, from its dump's
    /// description; a source that names none adds none.
    func testAModulesBoards() throws {
        let module = digest("A"), dump = digest("bios"), bare = digest("other")
        var book = try described(dump, bios("HHCN31WW"))
        XCTAssertEqual(book.boards(of: module), [])
        book.made(module, isEC: false, from: bare, cut: false)
        XCTAssertEqual(book.boards(of: module), [])
        book.made(module, isEC: false, from: dump, cut: false)
        XCTAssertEqual(book.boards(of: module), ["nm-d562"])
        for index in book.sources.indices where book.sources[index].dump == dump {
            book.sources[index].firmware = nil
            book.sources[index].withdrawn = ["fw1"]
        }
        XCTAssertEqual(book.boards(of: module), [], "withdrawn: the dump's description does not bring it back")
    }

    func testTheFirstSchemasFixtureReads() throws {
        let book = try JSONDecoder().decode(CatalogBook.self, from: fixture("book-1"))
        XCTAssertEqual(book.schema, 1)
        XCTAssertEqual(book.devices.first?.board, "NM-D562")
        XCTAssertNil(book.devices[1].model, "a model not known")
        XCTAssertEqual(book.firmware.first?.version, "HHCN31WW")
        XCTAssertNil(book.firmware[1].version, "an instance")
        XCTAssertEqual(book.dumps.first?.describedBy?.by, .console)
        XCTAssertEqual(book.dumps.first?.firmware, "fw3", "tied")
        XCTAssertNil(book.dumps[1].description)
        XCTAssertEqual(book.sources[1].word?.by, .agentPerson)
        XCTAssertNil(book.sources[2].dump, "a source the administrator gave with no dump")
        XCTAssertEqual(book.sources[2].withdrawn, ["fw9"])
        XCTAssertEqual(book.firmware(of: book.sources[1].module), ["fw4"])
        XCTAssertEqual(book.nextID, 5)
    }

    /// A book written before C4: its sources have no `by`, and every one with
    /// a dump reads as the create it was; writing the book again changes
    /// nothing.
    func testABookBeforeC4ReadsItsSourcesAsCreates() throws {
        let book = try JSONDecoder().decode(CatalogBook.self, from: fixture("book-1"))
        XCTAssertEqual(book.sources.count, 3)
        XCTAssertTrue(book.sources.filter { $0.dump != nil }.allSatisfy { $0.ways == [CatalogSource.byCreate] })
        XCTAssertEqual(book.sources[2].ways, [], "a source given with no dump was recorded by none")
        let again = try JSONDecoder().decode(CatalogBook.self, from: try JSONEncoder().encode(book))
        XCTAssertEqual(again, book)
    }

    func testANewerSchemaIsRefused() throws {
        var text = try XCTUnwrap(String(data: fixture("book-1"), encoding: .utf8))
        text = text.replacingOccurrences(of: "\"schema\" : 1", with: "\"schema\" : 2")
        XCTAssertThrowsError(try JSONDecoder().decode(CatalogBook.self, from: Data(text.utf8)))
    }

    // MARK: - §20.2: a source at create

    /// §20.2 cases 1 and 2: a described dump's firmware at once; the same
    /// module from a second dump of another version, two links.
    func testADescribedDumpGivesItsFirmwareAndASecondDumpASecondLink() throws {
        let one = digest("bios 1.20"), two = digest("bios 1.30"), module = digest("PeiCore")
        var book = try described(one, bios("HHCN31WW"))
        XCTAssertTrue(book.firmware.isEmpty, "describing a dump makes no firmware by itself")
        let source = book.made(module, isEC: false, from: one, cut: false)
        let first = try XCTUnwrap(source.firmware)
        XCTAssertEqual(book.dump(one)?.firmware, first, "the dump is tied")
        book.record(dump: two, file: nil)
        try book.describe(dump: two, bios("HHCN32WW"), word: admin)
        book.made(module, isEC: false, from: two, cut: false)
        XCTAssertEqual(book.firmware(of: module).count, 2)
        XCTAssertEqual(book.devices.count, 1, "one device, two versions")
    }

    /// §20.2 case 3: an undescribed dump gives nothing; describing it later
    /// gives the firmware to the sources already made.
    func testDescribingADumpLaterGivesItsSourcesTheirFirmware() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B")
        var book = CatalogBook()
        XCTAssertNil(book.made(a, isEC: false, from: dump, cut: false).firmware)
        book.made(b, isEC: false, from: dump, cut: false)
        try book.describe(dump: dump, bios("HHCN31WW"), word: admin)
        let tie = try XCTUnwrap(book.dump(dump)?.firmware)
        XCTAssertEqual(book.firmware(of: a), [tie])
        XCTAssertEqual(book.firmware(of: b), [tie])
    }

    /// §20.2 case 4: an EC image cut from a described BIOS dump joins the EC
    /// firmware a chip read of the same device holds it in; the BIOS dump is
    /// not tied to it.
    func testAnECImageCutFromABIOSJoinsTheChipReadsFirmware() throws {
        let chip = digest("chip read"), flash = digest("bios"), ec = digest("EC")
        var book = try described(chip, chipRead())
        let held = try XCTUnwrap(book.made(ec, isEC: true, from: chip, cut: false).firmware)
        book.record(dump: flash, file: nil)
        try book.describe(dump: flash, bios("HHCN31WW"), word: admin)
        let cut = book.made(ec, isEC: true, from: flash, cut: true)
        XCTAssertEqual(cut.firmware, held)
        XCTAssertEqual(book.firmware(of: ec), [held])
        XCTAssertNil(book.dump(flash)?.firmware, "the BIOS dump's tie is the BIOS's, and none is made")
    }

    /// §20.2 case 6: a dump added and removed with no module made from it
    /// leaves the book as it was.
    func testADumpAddedAndRemovedChangesNothing() throws {
        var book = CatalogBook()
        let before = book
        book.record(dump: digest("bios"), file: "SPI.bin")
        try book.describe(dump: digest("bios"), bios("HHCN31WW"), word: admin)
        book.forget(dump: digest("bios"))
        XCTAssertEqual(book, before)
    }

    func testOpeningAgainKeepsTheSource() throws {
        let dump = digest("bios"), module = digest("A")
        var book = CatalogBook()
        book.made(module, isEC: false, from: dump, cut: false)
        book.made(module, isEC: false, from: dump, cut: false)
        XCTAssertEqual(book.sources.count, 1, "one source per module and dump")
    }

    // MARK: - §20.1: an agent names the firmware

    /// Cases 1, 2 and 4: device, firmware and source made; the dump described
    /// as the agent's; again unchanged; the next module of the dump has it.
    func testAnAgentNamesTheFirmwareAndDescribesTheDump() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B")
        var book = CatalogBook()
        book.made(a, isEC: false, from: dump, cut: false)
        let result = try book.name(a, isEC: false, dump: nil, to: .device(legion), word: person)
        XCTAssertNotNil(result.madeDevice)
        XCTAssertNotNil(result.madeFirmware)
        XCTAssertEqual(result.source.word?.by, .agentPerson)
        XCTAssertEqual(book.dump(dump)?.describedBy?.by, .agentPerson)
        XCTAssertEqual(book.dump(dump)?.description?.board, "NM-D562")
        let again = try book.name(a, isEC: false, dump: nil, to: .device(legion), word: person)
        XCTAssertTrue(again.unchanged)
        XCTAssertEqual(book.made(b, isEC: false, from: dump, cut: false).firmware, result.madeFirmware)
    }

    func testTheDumpsOwnTextIsAgentDump() throws {
        let dump = digest("bios"), a = digest("A")
        var book = CatalogBook()
        book.made(a, isEC: false, from: dump, cut: false)
        XCTAssertEqual(try book.name(a, isEC: false, dump: nil, to: .device(legion), word: fromDMI).source.word?.by,
                       .agentDump)
    }

    /// Cases 5 and 6, and the source refusals.
    func testTheRefusals() throws {
        let dump = digest("bios"), a = digest("A"), ec = digest("EC")
        var book = try described(dump, bios("HHCN31WW"))
        book.made(a, isEC: false, from: dump, cut: false)
        let uefi = try XCTUnwrap(book.dump(dump)?.firmware)
        let other = CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: "IdeaPad Gaming 3", version: "H3CN20WW")
        refusal("described") { try book.name(a, isEC: false, dump: nil, to: .device(other), word: person) }
        book.made(ec, isEC: true, from: digest("chip"), cut: false)
        refusal("wrong_kind") { try book.name(ec, isEC: true, dump: nil, to: .firmware(uefi), word: person) }
        refusal("no_word") {
            try book.name(ec, isEC: true, dump: nil, to: .device(legion), word: CatalogWord(by: .agentPerson, quote: " "))
        }
        refusal("no_board") {
            try book.name(ec, isEC: true, dump: nil, to: .device(CatalogDeviceSpec(board: " ", vendor: "Lenovo",
                                                                                    model: "Legion 5")),
                          word: person)
        }
        refusal("no_source") { try book.name(digest("never made"), isEC: false, dump: nil, to: .device(legion), word: person) }
        refusal("no_firmware") { try book.name(ec, isEC: true, dump: nil, to: .firmware("fw99"), word: person) }
        refusal("bad_field") {
            try book.name(ec, isEC: true, dump: nil,
                          to: .device(CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: String(repeating: "x", count: 201))), word: person)
        }
        let twice = digest("two dumps")
        book.made(twice, isEC: false, from: digest("d1"), cut: false)
        book.made(twice, isEC: false, from: digest("d2"), cut: false)
        refusal("which_dump") { try book.name(twice, isEC: false, dump: nil, to: .device(legion), word: person) }
        refusal("no_link") { try book.withdraw(a, from: "fw99", word: person) }
        refusal("no_word") { try book.withdraw(a, from: uefi, word: fromDMI) }
    }

    /// Case 6: a model left out is not known; the console fills it in later
    /// and the module stays. A board is never not known.
    func testAModelLeftOutIsFilledInLater() throws {
        let dump = digest("chip"), ec = digest("EC")
        var book = CatalogBook()
        book.made(ec, isEC: true, from: dump, cut: false)
        let spec = CatalogDeviceSpec(board: "NM-D711", vendor: "Lenovo")
        let result = try book.name(ec, isEC: true, dump: nil, to: .device(spec),
                                   word: CatalogWord(by: .agentPerson, quote: "the person: NM-D711, the model is not known"))
        let device = try XCTUnwrap(result.madeDevice)
        XCTAssertNil(book.device(device)?.model)
        try book.setDevice(device, board: "NM-D711", vendor: "Lenovo", model: "LOQ 15", note: nil)
        XCTAssertEqual(book.firmware(of: ec), [try XCTUnwrap(result.madeFirmware)])
        refusal("no_board") { try book.setDevice(device, board: nil, vendor: "Lenovo", model: "LOQ 15", note: nil) }
        refusal("no_board") {
            try book.describe(dump: dump, CatalogDescription(board: nil, vendor: "Lenovo", profile: .ec), word: admin)
        }
    }

    /// Case 7: two BIOS dumps with no version, one module each, the same
    /// device named: two instances.
    func testTwoBIOSDumpsWithNoVersionAreTwoInstances() throws {
        let a = digest("A"), b = digest("B")
        var book = CatalogBook()
        book.made(a, isEC: false, from: digest("d1"), cut: false)
        book.made(b, isEC: false, from: digest("d2"), cut: false)
        let spec = CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: "Legion 5")
        let one = try book.name(a, isEC: false, dump: nil, to: .device(spec), word: person)
        let two = try book.name(b, isEC: false, dump: nil, to: .device(spec), word: person)
        XCTAssertNotEqual(one.source.firmware, two.source.firmware)
        XCTAssertEqual(book.devices.count, 1)
    }

    /// Case 8: withdrawing a firmware's only link; it and its device go, and
    /// opening the module again gives it nothing.
    func testWithdrawingTheOnlyLink() throws {
        let dump = digest("bios"), a = digest("A")
        var book = try described(dump, bios("HHCN31WW"))
        let firmware = try XCTUnwrap(book.made(a, isEC: false, from: dump, cut: false).firmware)
        try book.withdraw(a, from: firmware, word: admin)
        XCTAssertTrue(book.firmware.isEmpty)
        XCTAssertTrue(book.devices.isEmpty)
        XCTAssertNil(book.dump(dump)?.firmware)
        XCTAssertEqual(book.dump(dump)?.describedBy?.by, .console, "an administrator's description stays")
        XCTAssertNil(book.made(a, isEC: false, from: dump, cut: false).firmware)
    }

    /// Case 9: an EC module cut from a BIOS dump named by its reviewer: the
    /// BIOS dump stays undescribed.
    func testAnECReviewerDescribesNoBIOSDump() throws {
        let flash = digest("bios"), ec = digest("EC")
        var book = CatalogBook()
        book.made(ec, isEC: true, from: flash, cut: true)
        let spec = CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: "Legion 5", version: "1.20")
        let result = try book.name(ec, isEC: true, dump: nil, to: .device(spec), word: person)
        XCTAssertNil(book.dump(flash)?.description)
        XCTAssertNil(book.dump(flash)?.firmware)
        XCTAssertNil(book.firmware(try XCTUnwrap(result.source.firmware))?.version, "a cut EC image takes no version")
    }

    /// Case 10: one EC module from two undescribed dumps of one device with
    /// no version: one instance.
    func testOneECModuleFromTwoDumpsIsOneInstance() throws {
        let ec = digest("EC")
        var book = CatalogBook()
        book.made(ec, isEC: true, from: digest("orig"), cut: true)
        book.made(ec, isEC: true, from: digest("working"), cut: true)
        let spec = CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: "Legion 5")
        let first = try book.name(ec, isEC: true, dump: digest("orig"), to: .device(spec), word: person)
        let second = try book.name(ec, isEC: true, dump: digest("working"), to: .device(spec), word: person)
        XCTAssertEqual(first.source.firmware, second.source.firmware)
        XCTAssertEqual(book.firmware.count, 1)
    }

    /// Case 11: a tied dump's version corrected in the console; its next
    /// module goes to the same firmware.
    func testCorrectingATiedDumpEditsItsFirmware() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B")
        var book = try described(dump, bios("HHCN31WW"))
        let firmware = try XCTUnwrap(book.made(a, isEC: false, from: dump, cut: false).firmware)
        try book.describe(dump: dump, bios("HHCN32WW"), word: admin)
        XCTAssertEqual(book.firmware(firmware)?.version, "HHCN32WW")
        XCTAssertEqual(book.made(b, isEC: false, from: dump, cut: false).firmware, firmware)
        XCTAssertEqual(book.firmware.count, 1)
    }

    /// Case 12: an agent's wrong description withdrawn on the person's word:
    /// the dump is undescribed again, and opening again gives nothing.
    func testWithdrawingAnAgentsDescription() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B")
        var book = CatalogBook()
        book.made(a, isEC: false, from: dump, cut: false)
        let firmware = try XCTUnwrap(try book.name(a, isEC: false, dump: nil, to: .device(legion), word: fromDMI)
            .source.firmware)
        try book.withdraw(a, from: firmware, word: person)
        XCTAssertNil(book.dump(dump)?.description)
        XCTAssertNil(book.dump(dump)?.firmware)
        XCTAssertNil(book.made(a, isEC: false, from: dump, cut: false).firmware)
        XCTAssertNil(book.made(b, isEC: false, from: dump, cut: false).firmware, "the mistake does not come back")
        XCTAssertTrue(book.firmware.isEmpty)
    }

    func testAnAgentsDescriptionIsReplacedOnlyOnThePersonsWord() throws {
        let dump = digest("bios"), a = digest("A")
        var book = CatalogBook()
        book.made(a, isEC: false, from: dump, cut: false)
        try book.name(a, isEC: false, dump: nil, to: .device(legion), word: fromDMI)
        let other = CatalogDeviceSpec(board: "NM-D562", vendor: "Lenovo", model: "IdeaPad Gaming 3", version: "H3CN20WW")
        refusal("described") { try book.name(a, isEC: false, dump: nil, to: .device(other), word: fromDMI) }
        let moved = try book.name(a, isEC: false, dump: nil, to: .device(other), word: person)
        XCTAssertEqual(book.dump(dump)?.description?.model, "IdeaPad Gaming 3")
        XCTAssertEqual(book.firmware(of: a), [try XCTUnwrap(moved.source.firmware)])
        XCTAssertEqual(book.firmware.count, 1, "the wrong one goes")
    }

    /// Case 13: two sources giving one firmware, one withdrawal clears both.
    func testOneWithdrawalClearsEverySource() throws {
        let one = digest("read 1"), two = digest("read 2"), a = digest("A")
        var book = try described(one, bios("HHCN31WW"))
        book.record(dump: two, file: nil)
        try book.describe(dump: two, bios("HHCN31WW"), word: admin)
        book.made(a, isEC: false, from: one, cut: false)
        book.made(a, isEC: false, from: two, cut: false)
        let firmware = try XCTUnwrap(book.firmware(of: a).first)
        XCTAssertEqual(book.firmware(of: a), [firmware], "two reads of one version: one firmware")
        try book.withdraw(a, from: firmware, word: admin)
        XCTAssertTrue(book.firmware(of: a).isEmpty)
    }

    /// Case 14: two dumps tied to F, a module made from both, one dump's
    /// description changed: the module stands under both firmware.
    func testMovingADumpKeepsTheModulesTheOtherDumpHolds() throws {
        let one = digest("read 1"), two = digest("read 2"), shared = digest("Shared"), own = digest("Own")
        var book = try described(one, bios("HHCN31WW"))
        book.record(dump: two, file: nil)
        try book.describe(dump: two, bios("HHCN31WW"), word: admin)
        book.made(shared, isEC: false, from: one, cut: false)
        book.made(shared, isEC: false, from: two, cut: false)
        book.made(own, isEC: false, from: two, cut: false)
        let f = try XCTUnwrap(book.dump(one)?.firmware)
        try book.describe(dump: two, bios("HHCN32WW"), word: admin)
        let g = try XCTUnwrap(book.dump(two)?.firmware)
        XCTAssertNotEqual(f, g)
        XCTAssertEqual(Set(book.firmware(of: shared)), [f, g])
        XCTAssertEqual(book.firmware(of: own), [g])
        XCTAssertEqual(book.firmware(f)?.version, "HHCN31WW", "the firmware that stays is unchanged")
    }

    /// Case 15: an ec instance held by a chip read and a BIOS dump's EC cut:
    /// a version given through the chip read names that instance.
    func testAVersionGivenToAnECInstanceNamesIt() throws {
        let chip = digest("chip read"), flash = digest("bios"), ec = digest("EC")
        var book = try described(chip, chipRead())
        let instance = try XCTUnwrap(book.made(ec, isEC: true, from: chip, cut: false).firmware)
        book.record(dump: flash, file: nil)
        try book.describe(dump: flash, bios("HHCN31WW"), word: admin)
        book.made(ec, isEC: true, from: flash, cut: true)
        try book.describe(dump: chip, chipRead("1.20"), word: admin)
        XCTAssertEqual(book.firmware(instance)?.version, "1.20")
        XCTAssertEqual(book.firmware(of: ec), [instance])
        XCTAssertEqual(book.firmware.filter { $0.profile == .ec }.count, 1)
    }

    /// C5: an EC module is never joined to an ec firmware holding another;
    /// a second build with nothing to tell it apart is "Not identified", and
    /// the version the person names identifies it.
    func testASecondECBuildOfOneBoardIsNotIdentifiedUntilNamed() throws {
        let one = digest("EC build 1"), two = digest("EC build 2")
        var book = try described(digest("chip 1"), chipRead())
        let first = try XCTUnwrap(book.made(one, isEC: true, from: digest("chip 1"), cut: false).firmware)
        XCTAssertNil(book.firmware(first)?.identify, "the board's first ec firmware needs nothing")
        book.record(dump: digest("chip 2"), file: nil)
        try book.describe(dump: digest("chip 2"), chipRead(), word: admin)
        let source = book.made(two, isEC: true, from: digest("chip 2"), cut: false)
        let second = try XCTUnwrap(source.firmware)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(book.needsIdentity(source))
        try book.describe(dump: digest("chip 2"), chipRead("read 2026-12-01"), word: admin)
        XCTAssertEqual(book.firmware(second)?.version, "read 2026-12-01", "the same instance, named")
        XCTAssertNil(book.firmware(second)?.identify)
    }

    /// The Catalogue page: a source with no dump, on the person's word.
    func testTheConsoleGivesAFirmwareWithNoDump() throws {
        let ec = digest("4cd959a4")
        var book = CatalogBook()
        let spec = CatalogDeviceSpec(board: "NM-D711", vendor: "Lenovo")
        let result = try book.name(ec, isEC: true, dump: nil, to: .device(spec),
                                   word: CatalogWord(by: .console, quote: "d16, the chip read"))
        XCTAssertNil(result.source.dump)
        XCTAssertEqual(book.firmware(of: ec).count, 1)
    }

    /// An empty model is the board's device with no model; a model filled in
    /// later merges nothing by itself, the administrator merges.
    func testAnEmptyModelIsTheBoardsDeviceAndOnlyAMergeJoins() throws {
        let a = digest("A"), b = digest("B")
        var book = CatalogBook()
        book.made(a, isEC: false, from: digest("d1"), cut: false)
        book.made(b, isEC: false, from: digest("d2"), cut: false)
        let word = CatalogWord(by: .agentPerson, quote: "the person: NM-D711")
        let one = try book.name(a, isEC: false, dump: nil, to: .device(CatalogDeviceSpec(board: "NM-D711", version: "1.20")),
                                word: word)
        let two = try book.name(b, isEC: false, dump: nil,
                                to: .device(CatalogDeviceSpec(board: "nm-d711 ", model: "LOQ 15", version: "1.30")),
                                word: word)
        let d1 = try XCTUnwrap(one.madeDevice), d2 = try XCTUnwrap(two.madeDevice)
        XCTAssertNotEqual(d1, d2)
        try book.setDevice(d1, board: "NM-D711", vendor: nil, model: "LOQ 15", note: nil)
        XCTAssertEqual(book.devices.count, 2, "equal now, side by side")
        try book.mergeDevice(d2, into: d1)
        XCTAssertEqual(book.devices.count, 1)
        XCTAssertTrue(book.firmware.allSatisfy { $0.devices == [d1] })
    }

    // MARK: - C4: the walk's sources (CATALOG C4 and C6, §20.2 cases 10–17)

    /// §20.2 case 10: the walk finds two modules in a described BIOS dump:
    /// each a `walk` source, given the dump's firmware.
    func testAWalkFoundInADescribedDumpTakesItsFirmware() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B")
        var book = try described(dump, bios("HHCN31WW"))
        book.found(a, isEC: false, in: dump, cut: false)
        book.found(b, isEC: false, in: dump, cut: false)
        XCTAssertEqual(book.source(a, dump)?.ways, [CatalogSource.byWalk])
        XCTAssertEqual(book.source(b, dump)?.ways, [CatalogSource.byWalk])
        let tie = try XCTUnwrap(book.dump(dump)?.firmware)
        XCTAssertEqual(book.firmware(of: a), [tie])
        XCTAssertEqual(book.firmware(of: b), [tie], "the dump's firmware is given to both")
    }

    /// §20.2 "Found in a held dump": a source is one per module and dump
    /// whichever came first, with both ways it was recorded (§20 fixes no
    /// order between them).
    func testAWalkAndACreateOfOneModuleAreOneSource() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B")
        var book = try described(dump, bios("HHCN31WW"))
        book.found(a, isEC: false, in: dump, cut: false)
        book.made(a, isEC: false, from: dump, cut: false)
        XCTAssertEqual(book.sources(of: a).count, 1)
        XCTAssertEqual(Set(book.source(a, dump)?.ways ?? []), Set([CatalogSource.byWalk, CatalogSource.byCreate]))
        book.made(b, isEC: false, from: dump, cut: false)
        book.found(b, isEC: false, in: dump, cut: false)
        XCTAssertEqual(book.sources(of: b).count, 1)
        XCTAssertEqual(Set(book.source(b, dump)?.ways ?? []), Set([CatalogSource.byCreate, CatalogSource.byWalk]))
    }

    /// §20.2 case 12: a walk source in an undescribed dump has no firmware;
    /// describing the dump gives it one, without a create.
    func testADescribedDumpLaterGivesAWalkSourceItsFirmware() throws {
        let dump = digest("bios"), module = digest("A")
        var book = CatalogBook()
        XCTAssertNil(book.found(module, isEC: false, in: dump, cut: false).firmware)
        try book.describe(dump: dump, bios("HHCN31WW"), word: admin)
        let source = try XCTUnwrap(book.source(module, dump))
        XCTAssertNotNil(source.firmware, "the firmware is given")
        XCTAssertEqual(source.ways, [CatalogSource.byWalk], "without a create")
    }

    /// §20.2 case 13: a cut EC image the walk found in a described BIOS dump
    /// takes an ec firmware (C5), never the BIOS's.
    func testAWalkFoundCutECImageTakesAnECFirmware() throws {
        let flash = digest("bios"), dxe = digest("DxeA"), ec = digest("EC")
        var book = try described(flash, bios("HHCN31WW"))
        book.found(dxe, isEC: false, in: flash, cut: false)
        let uefi = try XCTUnwrap(book.dump(flash)?.firmware)
        let cut = try XCTUnwrap(book.found(ec, isEC: true, in: flash, cut: true).firmware)
        XCTAssertEqual(book.firmware(cut)?.profile, .ec)
        XCTAssertNotEqual(cut, uefi)
        XCTAssertEqual(book.dump(flash)?.firmware, uefi, "the BIOS dump keeps its own tie")
        XCTAssertEqual(book.firmware(of: ec), [cut], "the EC module stands under its ec firmware, never the BIOS's")
        // C5: the same EC module the walk finds in a second BIOS dump of the
        // board is the same ec firmware.
        let second = digest("bios 2")
        book.record(dump: second, file: nil)
        try book.describe(dump: second, bios("HHCN31WW"), word: admin)
        XCTAssertEqual(book.found(ec, isEC: true, in: second, cut: true).firmware, cut,
                       "the board's ec firmware already holding the module")
    }

    /// §20.2 case 16: a firmware withdrawn from a walk source (C6) is not
    /// given again when the walk finds the module in the dump once more.
    func testAWalkDoesNotGiveBackAWithdrawnFirmware() throws {
        let dump = digest("bios"), module = digest("A")
        var book = try described(dump, bios("HHCN31WW"))
        let firmware = try XCTUnwrap(book.found(module, isEC: false, in: dump, cut: false).firmware)
        try book.withdraw(module, from: firmware, word: person)
        let again = book.found(module, isEC: false, in: dump, cut: false)
        XCTAssertNil(again.firmware)
        XCTAssertTrue(again.withdrawn.contains(firmware))
    }

    /// C6 "An agent's description is withdrawn as a whole": every walk source
    /// of the dump is left with no firmware, and the refusals stand.
    func testWithdrawingAnAgentsDescriptionTakesEveryWalkSource() throws {
        let dump = digest("bios"), a = digest("A"), b = digest("B"), c = digest("C")
        var book = CatalogBook()
        book.made(a, isEC: false, from: dump, cut: false)
        try book.name(a, isEC: false, dump: nil, to: .device(legion), word: person)
        book.found(b, isEC: false, in: dump, cut: false)
        book.found(c, isEC: false, in: dump, cut: false)
        let tie = try XCTUnwrap(book.source(a, dump)?.firmware, "the named module has the tie")
        XCTAssertEqual(book.source(b, dump)?.firmware, tie, "the walk sources took the tie")
        XCTAssertEqual(book.source(c, dump)?.firmware, tie)
        try book.withdrawDescription(of: dump, word: person)
        XCTAssertNil(book.source(a, dump)?.firmware)
        XCTAssertNil(book.source(b, dump)?.firmware)
        XCTAssertNil(book.source(c, dump)?.firmware)
        XCTAssertNil(book.dump(dump)?.description)
        XCTAssertTrue(book.firmware.isEmpty)
        let two = digest("bios 2")
        book.record(dump: two, file: nil)
        try book.describe(dump: two, bios("HHCN32WW"), word: admin)
        refusal("described") { try book.withdrawDescription(of: two, word: person) }
        let three = digest("bios 3")
        book.record(dump: three, file: nil)
        refusal("no_link") { try book.withdrawDescription(of: three, word: person) }
        // no_word on an agent-described dump, so the refusal does not rest on
        // the order of the described and no_word checks (§20.2 fixes none).
        let four = digest("bios 4")
        book.record(dump: four, file: nil)
        try book.describe(dump: four, bios("HHCN33WW"), word: person)
        refusal("no_word") { try book.withdrawDescription(of: four, word: fromDMI) }
    }

    /// C4: what the walk found in a held dump is kept per dump and walk
    /// version; an EC image in a BIOS flash is the only cut (C5).
    func testAFindsAreKeptPerWalkVersion() throws {
        let dump = digest("bios")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1, entries: [
            CatalogEntry(module: digest("A"), name: "A.ffs", kind: "PEIM"),
            CatalogEntry(module: digest("EC"), name: nil, kind: "EC", offset: 0x1000, extent: 0x8000),
        ])
        try store.writeFinds(finds)
        XCTAssertEqual(try store.finds(of: dump, walk: 1), finds)
        XCTAssertNil(try store.finds(of: dump, walk: 2), "not walked at that version")
        let read = try XCTUnwrap(try store.finds(of: dump, walk: 1))
        XCTAssertTrue(read.isCut(read.entries[1]), "an EC image in a BIOS flash")
        XCTAssertFalse(read.isCut(read.entries[0]))
        let chip = CatalogFinds(dump: digest("chip read"), profile: .ec, walk: 1,
                                entries: [CatalogEntry(module: digest("EC"), name: nil, kind: "EC")])
        XCTAssertFalse(chip.isCut(chip.entries[0]), "an EC dump's own image is no cut")
    }

    // MARK: - Compositions (CATALOG C3, §20.2)

    private func uefi(_ model: String?, _ version: String?, board: String = "LA-L181P") -> CatalogDescription {
        CatalogDescription(board: board, vendor: "Acer", model: model, version: version, profile: .uefi)
    }

    private func dump(_ book: inout CatalogBook, _ name: String, walk: Int = 1, modules: String,
                      _ description: CatalogDescription) throws -> SHA256Digest {
        let sha = digest(name)
        book.record(dump: sha, file: "\(name).bin")
        XCTAssertTrue(book.setComposition(of: sha, walk: walk, fingerprint: digest(modules)))
        try book.describe(dump: sha, description, word: admin)
        return sha
    }

    /// §20.1 case 7a, §20.2 case 8: a dump whose composition equals a tied
    /// dump's of the same board is that firmware, its model not added.
    func testAnEqualCompositionIsTheSameFirmwareWhateverTheModel() throws {
        var book = CatalogBook()
        let nitro = try dump(&book, "nitro", modules: "set 1", uefi("Nitro 5", "V1.07"))
        let tied = try XCTUnwrap(book.made(digest("DxeA"), isEC: false, from: nitro, cut: false).firmware)
        let helios = try dump(&book, "helios", modules: "set 1", uefi("Predator Helios", nil))
        let source = book.made(digest("DxeA"), isEC: false, from: helios, cut: false)
        XCTAssertEqual(source.firmware, tied)
        XCTAssertFalse(book.needsIdentity(source))
        XCTAssertEqual(book.firmware(tied)?.devices.count, 1, "the model is not added")
        XCTAssertFalse(book.devices.contains { $0.model == "Predator Helios" })
    }

    /// §20.1 case 7: a differing composition naming nothing that tells it
    /// apart goes to "Not identified" under its board; naming its version
    /// edits that instance.
    func testADifferingDumpIsNotIdentifiedUntilItsVersionIsNamed() throws {
        var book = CatalogBook()
        let nitro = try dump(&book, "nitro", modules: "set 1", uefi("Nitro 5", "V1.07"))
        book.made(digest("DxeA"), isEC: false, from: nitro, cut: false)
        let other = digest("other")
        book.record(dump: other, file: nil)
        book.setComposition(of: other, walk: 1, fingerprint: digest("set 2"))
        book.made(digest("DxeB"), isEC: false, from: other, cut: false)
        let named = try book.name(digest("DxeB"), isEC: false, dump: nil,
                                  to: .device(CatalogDeviceSpec(board: "LA-L181P", model: "Nitro 5")), word: person)
        XCTAssertTrue(named.identify)
        let instance = try XCTUnwrap(named.source.firmware)
        XCTAssertNil(book.firmware(instance)?.version)
        let again = try book.name(digest("DxeB"), isEC: false, dump: nil,
                                  to: .device(CatalogDeviceSpec(board: "LA-L181P", version: "V1.08")), word: fromDMI)
        XCTAssertFalse(again.identify)
        XCTAssertEqual(again.source.firmware, instance, "the instance is named, not replaced")
        XCTAssertEqual(book.firmware(instance)?.version, "V1.08")
        XCTAssertEqual(book.dump(other)?.description?.model, "Nitro 5", "the filled field stays")
    }

    /// A differing composition with another model is told apart by it.
    func testAnotherModelTellsADifferingDumpApart() throws {
        var book = CatalogBook()
        let nitro = try dump(&book, "nitro", modules: "set 1", uefi("Nitro 5", nil))
        book.made(digest("DxeA"), isEC: false, from: nitro, cut: false)
        let helios = try dump(&book, "helios", modules: "set 2", uefi("Predator Helios", nil))
        let source = book.made(digest("DxeB"), isEC: false, from: helios, cut: false)
        XCTAssertFalse(book.needsIdentity(source))
        XCTAssertEqual(book.devices.count, 2)
    }

    /// One model and version, two compositions: two firmware and a conflict
    /// for the administrator (perhaps a damaged read).
    func testOneVersionWithTwoCompositionsIsAConflict() throws {
        var book = CatalogBook()
        let good = try dump(&book, "good", modules: "set 1", uefi("Nitro 5", "V1.07"))
        let first = try XCTUnwrap(book.made(digest("DxeA"), isEC: false, from: good, cut: false).firmware)
        let damaged = try dump(&book, "damaged", modules: "set 1, one module bad", uefi("Nitro 5", "V1.07"))
        let second = try XCTUnwrap(book.made(digest("DxeA"), isEC: false, from: damaged, cut: false).firmware)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(book.conflicts(of: first), [second])
    }

    /// §20.2 cases 7 and 9: a composition is kept per walk version; a
    /// different one at the same version is not taken; two dumps compare only
    /// at a version both have, and otherwise by description, where an empty
    /// version never joins another dump's instance.
    func testCompositionsAreKeptAndComparedPerWalkVersion() throws {
        var book = CatalogBook()
        let sha = digest("app dump")
        XCTAssertTrue(book.setComposition(of: sha, walk: 1, fingerprint: digest("set 1")))
        XCTAssertFalse(book.setComposition(of: sha, walk: 1, fingerprint: digest("set 1b")), "bad_composition")
        XCTAssertTrue(book.setComposition(of: sha, walk: 2, fingerprint: digest("set 1+")), "kept beside the first")
        XCTAssertEqual(book.dump(sha)?.fingerprints?.count, 2)

        let old = try dump(&book, "old walk", walk: 1, modules: "set 1", uefi(nil, nil))
        let one = try XCTUnwrap(book.made(digest("A"), isEC: false, from: old, cut: false).firmware)
        let new = try dump(&book, "new walk", walk: 3, modules: "set 1", uefi(nil, nil))
        let two = try XCTUnwrap(book.made(digest("A"), isEC: false, from: new, cut: false).firmware)
        XCTAssertNotEqual(one, two, "no walk version in common: by description, and an empty version never matches")
        XCTAssertFalse(book.needsIdentity(try XCTUnwrap(book.source(digest("A"), new))))
    }

    func testAnIdIsNeverGivenTwice() throws {
        let dump = digest("bios"), a = digest("A")
        var book = try described(dump, bios("HHCN31WW"))
        let first = try XCTUnwrap(book.made(a, isEC: false, from: dump, cut: false).firmware)
        try book.withdraw(a, from: first, word: admin)
        book.made(digest("B"), isEC: false, from: dump, cut: false)
        XCTAssertNotEqual(book.dump(dump)?.firmware, first)
    }
}
