import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The catalogue on the host (TOOL_CONTRACTS §20–§20.2): a source recorded at
/// create with the dump's composition, a description by the console, a link
/// by an agent, the answer `code_catalog` gives and the refusals of both
/// tools. In memory: the store, no Ghidra — a module's analysis is put in the
/// store as a publish would put it.
final class CatalogHostTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private var host: GhidraHost!
    private let recipe = AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatalogHost-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "CatalogHostTests"),
                          writer: store)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }

    /// A module's analysis in the store, as a publish leaves it.
    @discardableResult
    private func publish(_ name: String) throws -> SHA256Digest {
        let module = ModuleIdentity(sha256: digest(name), size: name.utf8.count, name: name)
        let artifact = try JSONSerialization.data(withJSONObject: [
            "functions": [["entry": "0x10", "name": "Entry", "c": "void Entry(void) {}"]], "types": []])
        _ = try store.putAnalysis(module: module, recipe: recipe, artifact: artifact,
                                  reading: AnalysisReading(rev: 1))
        return module.sha256
    }

    private func composition(_ dump: SHA256Digest, _ modules: [String], walk: Int = 1) -> CatalogComposition {
        CatalogComposition(dump: dump, profile: .uefi, walk: walk,
                           entries: modules.map { CatalogEntry(module: digest($0), name: $0, kind: "PE32") })
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A node's modules, whatever their readiness.
    private func total(_ counts: Any?) -> Int {
        ((counts as? [String: Any]) ?? [:]).values.compactMap { $0 as? Int }.reduce(0, +)
    }

    private func body(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func refused(_ code: String, _ body: () async throws -> Data,
                         file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("not refused", file: file, line: line)
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, code, error.message, file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }

    /// §20.2: a create from an undescribed dump records the source and its
    /// composition, and its `catalog` says nothing names the firmware yet;
    /// the console's description then puts the published module under its
    /// board, and `code_catalog` lists the board.
    func testACreateRecordsTheSourceAndADescriptionPutsTheModuleUnderItsBoard() async throws {
        let module = try publish("PeiCore")
        let dump = digest("dump-1")
        let made = await host.recordCatalogSource(module: module, isEC: false, origin: CatalogOrigin(
            dump: dump, file: "LA-L181P.bin", composition: composition(dump, ["PeiCore", "DxeCore"])))
        let catalog = try XCTUnwrap(made)
        XCTAssertNil(catalog["notes"])
        XCTAssertEqual(try store.composition(of: dump, walk: 1)?.entries.count, 2)
        let before = try json(try await host.catalog(CatalogQuery()))
        XCTAssertEqual((before["boards"] as? [Any])?.count, 0)
        XCTAssertEqual(total(before["unknown"]), 1)

        _ = try await host.describeCatalogDump(try body(["dump": dump.hex, "board": "LA-L181P", "model": "Nitro 5",
                                                   "vendor": "Acer", "version": "1.20"]), by: "admin")
        let after = try json(try await host.catalog(CatalogQuery()))
        let boards = try XCTUnwrap(after["boards"] as? [[String: Any]])
        XCTAssertEqual(boards.count, 1)
        XCTAssertEqual(boards.first?["board"] as? String, "LA-L181P")
        let firmware = try XCTUnwrap((boards.first?["firmware"] as? [[String: Any]])?.first)
        XCTAssertEqual(firmware["version"] as? String, "1.20")
        let id = try XCTUnwrap(firmware["id"] as? String)
        let modules = try json(try await host.catalog(CatalogQuery(subject: .firmware(id))))
        let listed = try XCTUnwrap((modules["firmware"] as? [String: Any])?["modules"] as? [[String: Any]])
        XCTAssertEqual(listed.map { $0["name"] as? String }, ["PeiCore"])
        XCTAssertEqual(total(after["unknown"]), 0)
    }

    /// §20.2: a composition that differs from the one kept at the same walk
    /// version is not kept, and the create goes on with `bad_composition`.
    func testADifferingCompositionAtTheSameWalkIsNotedAndNotKept() async throws {
        let module = try publish("PeiCore")
        let dump = digest("dump-2")
        _ = await host.recordCatalogSource(module: module, isEC: false,
                                           origin: CatalogOrigin(dump: dump, composition: composition(dump, ["PeiCore"])))
        let again = await host.recordCatalogSource(module: module, isEC: false, origin: CatalogOrigin(
            dump: dump, composition: composition(dump, ["PeiCore", "Other"])))
        XCTAssertEqual(try XCTUnwrap(again)["notes"] as? [String], ["bad_composition"])
        XCTAssertEqual(try store.composition(of: dump, walk: 1)?.entries.count, 1)
    }

    /// §20 "Cost": a module written into the store by another way than this
    /// host's publish — the store's routes, its command line — is in the
    /// next answer: the states kept are read again where a module's folder
    /// changed.
    func testAModuleTheStoreGotAnotherWayIsInTheNextAnswer() async throws {
        try publish("PeiCore")
        let first = try json(try await host.catalog(CatalogQuery()))
        XCTAssertEqual(total(first["unknown"]), 1)
        try publish("DxeCore")
        let second = try json(try await host.catalog(CatalogQuery()))
        XCTAssertEqual(total(second["unknown"]), 2)
    }

    /// §20.1: an agent names the firmware with `device`; the board is
    /// required, and a word that is not the dump's, the person's or the
    /// context's is refused.
    func testALinkNeedsTheBoardAndAWord() async throws {
        let module = try publish("PeiCore")
        let dump = digest("dump-3")
        _ = await host.recordCatalogSource(module: module, isEC: false, origin: CatalogOrigin(dump: dump))
        await refused("no_board") {
            try await self.host.catalogLink(try self.body(["module": module.hex, "word": "person", "quote": "the person said",
                                                           "device": ["model": "Nitro 5"]]))
        }
        await refused("no_word") {
            try await self.host.catalogLink(try self.body(["module": module.hex, "word": "file", "quote": "x",
                                                           "device": ["board": "LA-L181P"]]))
        }
        await refused("one_target") {
            try await self.host.catalogLink(try self.body(["module": module.hex, "word": "person", "quote": "x"]))
        }
        let linked = try json(try await host.catalogLink(try body([
            "module": module.hex, "word": "person", "quote": "the person: LA-L181P, Nitro 5, BIOS 1.20",
            "device": ["board": "LA-L181P", "model": "Nitro 5", "version": "1.20"]])))
        XCTAssertNotNil(linked["module"] ?? linked["source"] ?? linked["made"])
        let listing = try json(try await host.catalog(CatalogQuery()))
        let boards = try XCTUnwrap(listing["boards"] as? [[String: Any]])
        XCTAssertEqual(boards.map { $0["board"] as? String }, ["LA-L181P"])
    }

    /// §20: one subject at most, a page that is not this tool's is refused,
    /// and a firmware nobody listed is not found.
    func testTheReadRefusesTwoSubjectsAStalePageAndAnUnknownFirmware() async throws {
        await refused("one_subject") {
            try await self.host.catalog(try self.body(["board": "board:x", "unknown": true]))
        }
        await refused("stale_page") { try await self.host.catalog(try self.body(["after": "nonsense"])) }
        await refused("stale_page") { try await self.host.catalog(try self.body(["after": "000000000000.0"])) }
        await refused("no_firmware") { try await self.host.catalog(try self.body(["firmware": "fw-none"])) }
        await refused("bad_field") { try await self.host.catalog(try self.body(["limit": 0])) }
    }

    /// CATALOG C10: the republish job takes a `uefi` firmware's modules and
    /// refuses an `ec` firmware's.
    func testRepublishByFirmwareTakesUEFIAndRefusesEC() async throws {
        let module = try publish("PeiCore")
        let dump = digest("dump-4")
        _ = await host.recordCatalogSource(module: module, isEC: false, origin: CatalogOrigin(dump: dump))
        _ = try await host.describeCatalogDump(try body(["dump": dump.hex, "board": "NM-D562", "version": "1.0", "profile": "uefi"]), by: "admin")
        let ec = try publish("IT8227E")
        let ecDump = digest("dump-ec")
        _ = await host.recordCatalogSource(module: ec, isEC: true, origin: CatalogOrigin(dump: ecDump))
        _ = try await host.describeCatalogDump(try body(["dump": ecDump.hex, "board": "NM-D562", "profile": "ec",
                                                   "version": "EC 2.0"]), by: "admin")
        let listing = try json(try await host.catalog(CatalogQuery()))
        let board = try XCTUnwrap(listing["boards"] as? [[String: Any]]).first
        let firmware = try XCTUnwrap(board?["firmware"] as? [[String: Any]])
        let uefi = try XCTUnwrap(firmware.first { $0["profile"] as? String == "uefi" }?["id"] as? String)
        let ecFirmware = try XCTUnwrap(firmware.first { $0["profile"] as? String == "ec" }?["id"] as? String)
        let modules = try await host.republishModules(firmware: uefi)
        XCTAssertEqual(modules, [module])
        do {
            _ = try await host.republishModules(firmware: ecFirmware)
            XCTFail("an EC firmware was republished")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, "wrong_kind")
        }
    }

    /// CATALOG, Order 6: two dumps of one board with different modules and
    /// nothing named that tells the second apart — "Not identified" — and the
    /// console shows which modules differ; naming its version in the
    /// console's firmware form resolves it.
    func testTheConsoleShowsWhatTellsAFirmwareApartAndResolvesIt() async throws {
        let core = try publish("PeiCore")
        let first = digest("dump-a"), second = digest("dump-b")
        _ = await host.recordCatalogSource(module: core, isEC: false, origin: CatalogOrigin(
            dump: first, composition: composition(first, ["PeiCore", "Nitro"])))
        _ = try await host.describeCatalogDump(try body(["dump": first.hex, "board": "LA-L181P", "version": "1.20"]), by: "admin")
        let other = try publish("Helios")
        _ = await host.recordCatalogSource(module: other, isEC: false, origin: CatalogOrigin(
            dump: second, composition: composition(second, ["PeiCore", "Helios"])))
        _ = try await host.describeCatalogDump(try body(["dump": second.hex, "board": "LA-L181P"]), by: "admin")
        let listing = try json(try await host.catalog(CatalogQuery()))
        let firmware = try XCTUnwrap((listing["boards"] as? [[String: Any]])?.flatMap { $0["firmware"] as? [[String: Any]] ?? [] })
        let unnamed = try XCTUnwrap(firmware.first { $0["identify"] as? Bool == true })
        let id = try XCTUnwrap(unnamed["id"] as? String)
        let differences = try json(try await host.catalogDifferences(id))
        let row = try XCTUnwrap((differences["others"] as? [[String: Any]])?.first)
        XCTAssertEqual((row["only_here"] as? [[String: String]])?.map { $0["name"] }, ["Helios"])
        XCTAssertEqual((row["only_there"] as? [[String: String]])?.map { $0["name"] }, ["Nitro"])

        _ = try await host.editCatalog(try body(["action": "firmware", "id": id, "version": "1.20 Helios"]))
        let after = try json(try await host.catalog(CatalogQuery()))
        let named = try XCTUnwrap((after["boards"] as? [[String: Any]])?.flatMap { $0["firmware"] as? [[String: Any]] ?? [] })
        XCTAssertEqual(Set(named.compactMap { $0["version"] as? String }), ["1.20", "1.20 Helios"])
        await refused("bad_field") { try await self.host.editCatalog(try self.body(["action": "rename"])) }
        await refused("no_board") {
            let book = try JSONSerialization.jsonObject(with: try await self.host.catalogBookJSON()) as? [String: Any]
            let device = try XCTUnwrap((book?["devices"] as? [[String: Any]])?.first?["id"] as? String)
            return try await self.host.editCatalog(try self.body(["action": "device", "id": device, "board": ""]))
        }
    }

    /// §20 "Cost": a publish of the same recipe rewrites its manifest in
    /// place, behind the host — the store's routes, its command line — and
    /// the next answer has the new revision.
    func testAManifestRewrittenInPlaceIsInTheNextAnswer() async throws {
        let module = ModuleIdentity(sha256: digest("PeiCore"), size: 7, name: "PeiCore")
        let artifact = try JSONSerialization.data(withJSONObject: ["functions": [], "types": []])
        _ = try store.putAnalysis(module: module, recipe: recipe, artifact: artifact, reading: AnalysisReading(rev: 1))
        let first = try json(try await host.catalog(CatalogQuery(subject: .unknown)))
        XCTAssertEqual((first["modules"] as? [[String: Any]])?.first?["revision"] as? Int, 1)
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = try store.putAnalysis(module: module, recipe: recipe, artifact: artifact, reading: AnalysisReading(rev: 2))
        let second = try json(try await host.catalog(CatalogQuery(subject: .unknown)))
        XCTAssertEqual((second["modules"] as? [[String: Any]])?.first?["revision"] as? Int, 2)
    }

    /// §20.2: the composition comes by a request of its own before the
    /// create; one that differs from the kept one is not taken, and the next
    /// create says `bad_composition`.
    func testACompositionByItsOwnRequestIsKeptAndADifferingOneNoted() async throws {
        let module = try publish("PeiCore")
        let dump = digest("dump-c")
        let kept = try json(try await host.recordComposition(try JSONEncoder().encode(composition(dump, ["PeiCore"]))))
        XCTAssertEqual(kept["notes"] as? [String], [])
        let made = await host.recordCatalogSource(module: module, isEC: false, origin: CatalogOrigin(dump: dump))
        XCTAssertNil(try XCTUnwrap(made)["notes"])
        let differing = try json(try await host.recordComposition(
            try JSONEncoder().encode(composition(dump, ["PeiCore", "Other"]))))
        XCTAssertEqual(differing["notes"] as? [String], ["bad_composition"])
        let again = await host.recordCatalogSource(module: module, isEC: false, origin: CatalogOrigin(dump: dump))
        XCTAssertEqual(try XCTUnwrap(again)["notes"] as? [String], ["bad_composition"])
        XCTAssertEqual(try store.composition(of: dump, walk: 1)?.entries.count, 1)
        await refused("bad_field") { try await self.host.recordComposition(Data("{}".utf8)) }
    }

    /// The profile is part of a dump's description: given, or the kept
    /// composition's; with neither, refused, never a BIOS dump by default.
    func testADescriptionWithNoProfileTakesTheCompositionsOrIsRefused() async throws {
        let bare = digest("dump-bare")
        let module = try publish("IT8227E")
        _ = await host.recordCatalogSource(module: module, isEC: true, origin: CatalogOrigin(dump: bare))
        await refused("bad_field") {
            try await self.host.describeCatalogDump(try self.body(["dump": bare.hex, "board": "NM-D711"]), by: "admin")
        }
        let ec = digest("dump-ec-kept")
        let ecComposition = CatalogComposition(dump: ec, profile: .ec, walk: 1,
                                               entries: [CatalogEntry(module: module, name: "IT8227E", kind: "EC")])
        try await host.recordComposition(ecComposition)
        _ = await host.recordCatalogSource(module: module, isEC: true, origin: CatalogOrigin(dump: ec))
        _ = try await host.describeCatalogDump(try body(["dump": ec.hex, "board": "NM-D711"]), by: "admin")
        let book = try store.catalogBook()
        XCTAssertEqual(book.dump(ec)?.description?.profile, .ec)
    }

    /// The console's word: a link the console makes is `console`'s, whatever
    /// the body says.
    func testTheConsolesLinkIsTheConsolesWord() throws {
        let request = try GhidraHost.catalogLinkRequest(try body([
            "module": "ab", "word": "person", "quote": "x", "device": ["board": "B"]]), console: true)
        XCTAssertEqual(request.word.by, .console)
    }

    // MARK: - C4: the walk's sources on the host (CATALOG C4 and C6, §20.2 cases 10–17)

    /// §20.2 cases 10 and 15a: a held dump's walk gives the modules of the
    /// store found in it a `walk` source, and leaves the ones no store holds;
    /// the finds are kept, and the dump is not given a source twice.
    func testAHeldDumpWalkedFindsTheStoreModulesOnce() async throws {
        let a = try publish("A")
        _ = await host.catalogStatesNow()
        let dump = digest("dump-c4")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1, entries: [
            CatalogEntry(module: digest("A"), name: "A", kind: "PE32"),
            CatalogEntry(module: digest("X"), name: "X", kind: "PE32"),
        ])
        let held = await host.catalogHold([dump], walk: 1)
        XCTAssertEqual(held, [dump], "no finds kept yet")
        let walked = try await host.catalogWalked(composition(dump, ["A", "X"]), finds: finds)
        XCTAssertEqual(walked.found, 1, "only A is of the store")
        XCTAssertEqual(walked.new, 1)
        let book = try store.catalogBook()
        XCTAssertEqual(book.source(a, dump)?.ways, ["walk"])
        XCTAssertNil(book.source(digest("X"), dump), "X is of no store")
        let heldAgain = await host.catalogHold([dump], walk: 1)
        XCTAssertEqual(heldAgain, [], "the finds are kept")
        let again = try await host.catalogWalked(composition(dump, ["A", "X"]), finds: finds)
        XCTAssertEqual(again.found, 1)
        XCTAssertEqual(again.new, 0, "the source is already there")
    }

    /// C4 "for each dump the server holds": a dump the server does not hold
    /// is not walked — no source, whatever the store holds of it.
    func testAWalkOfADumpNotHeldRecordsNothing() async throws {
        let a = try publish("A")
        _ = await host.catalogStatesNow()
        let dump = digest("dump-not-held")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1,
                                 entries: [CatalogEntry(module: a, name: "A", kind: "PE32")])
        let walked = try await host.catalogWalked(composition(dump, ["A"]), finds: finds)
        XCTAssertEqual(walked.found, 0)
        XCTAssertEqual(walked.new, 0)
        XCTAssertNil(try store.catalogBook().source(a, dump))
    }

    /// §20.2 cases 14 and 15a: a module published after the dump's walk gets
    /// its `walk` source from the index, without walking anything. The helper
    /// `publish(_:)` writes the store behind the host, so the source is given
    /// by `catalogFindSources(of:)`, as the host's publish route gives it.
    func testAModulePublishedAfterTheWalkGetsItsSourceFromTheIndex() async throws {
        let m = digest("M")
        let dump = digest("dump-m")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1,
                                 entries: [CatalogEntry(module: m, name: "M", kind: "PE32")])
        _ = await host.catalogHold([dump], walk: 1)
        let walked = try await host.catalogWalked(composition(dump, ["M"]), finds: finds)
        XCTAssertEqual(walked.found, 0, "M is not of the store yet")
        XCTAssertNil(try store.catalogBook().source(m, dump))
        _ = try publish("M")
        await host.catalogFindSources(of: m)
        XCTAssertEqual(try store.catalogBook().source(m, dump)?.ways, ["walk"])
    }

    /// §20.2 case 10: a described dump walked with a published module: the
    /// module's source is listed with `walk` and the dump's firmware, and the
    /// answer opened again keeps the firmware.
    func testAWalkedModuleOfADescribedDumpIsListedWithItsFirmware() async throws {
        let module = try publish("PeiCore")
        _ = await host.catalogStatesNow()
        let dump = digest("dump-c4-described")
        try await host.describeCatalogDump(dump, file: nil, CatalogDescription(board: "NM-D562", profile: .uefi),
                                           by: "admin")
        _ = await host.catalogHold([dump], walk: 1)
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1,
                                 entries: [CatalogEntry(module: module, name: "PeiCore", kind: "PE32")])
        _ = try await host.catalogWalked(composition(dump, ["PeiCore"]), finds: finds)
        let answer = try await host.catalog(CatalogQuery(subject: .module(module.hex)))
        let object = try json(answer)
        let sources = try XCTUnwrap(object["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources.first?["by"] as? [String], ["walk"])
        XCTAssertFalse(sources.first?["firmware"] is NSNull)
        let opened = try XCTUnwrap(GhidraHost.openedCatalog(answer))
        XCTAssertFalse(opened["firmware"] is NSNull)
    }

    /// §20.2: a module with no source and no link has no `catalog` to open.
    func testTheOpenedCatalogOfAModuleWithNoSourceAndNoLinkIsNil() async throws {
        let module = try publish("Nobody")
        let answer = try await host.catalog(CatalogQuery(subject: .module(module.hex)))
        XCTAssertNil(GhidraHost.openedCatalog(answer))
    }

    /// C6: an agent's description of a dump withdrawn as a whole takes every
    /// link of it, however its source was recorded; a console's description
    /// is refused.
    func testAWholeDescriptionWithdrawTakesEveryLinkOfTheDump() async throws {
        let dump = digest("dump-agent")
        let first = try publish("First")
        _ = await host.recordCatalogSource(module: first, isEC: false, origin: CatalogOrigin(dump: dump))
        _ = try await host.catalogLink(try body(["module": first.hex, "word": "person",
                                                  "quote": "the person: NM-D562, Legion 5, 1.20",
                                                  "device": ["board": "NM-D562", "model": "Legion 5",
                                                             "version": "1.20"]]))
        let book = try store.catalogBook()
        let tie = try XCTUnwrap(book.firmware(of: first).first)
        let second = try publish("Second")
        _ = await host.catalogStatesNow()
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1, entries: [
            CatalogEntry(module: first, name: "First", kind: "PE32"),
            CatalogEntry(module: second, name: "Second", kind: "PE32"),
        ])
        _ = await host.catalogHold([dump], walk: 1)
        let walked = try await host.catalogWalked(composition(dump, ["First", "Second"]), finds: finds)
        XCTAssertEqual(walked.found, 2)
        XCTAssertEqual(walked.new, 1)
        XCTAssertEqual(try store.catalogBook().source(second, dump)?.firmware, tie, "the second module is linked")
        _ = try await host.catalogLink(try body(["module": first.hex, "dump": dump.hex, "withdraw": true,
                                                  "word": "person", "quote": "the person: wrong board"]))
        let after = try store.catalogBook()
        XCTAssertNil(after.source(first, dump)?.firmware)
        XCTAssertNil(after.source(second, dump)?.firmware)
        XCTAssertNil(after.dump(dump)?.description)
        XCTAssertTrue(after.firmware.isEmpty)

        let consoleDump = digest("dump-console")
        let other = try publish("Other")
        _ = await host.recordCatalogSource(module: other, isEC: false, origin: CatalogOrigin(dump: consoleDump))
        try await host.describeCatalogDump(consoleDump, file: nil, CatalogDescription(board: "NM-D562", profile: .uefi),
                                           by: "admin")
        await refused("described") {
            try await self.host.catalogLink(try self.body(["module": other.hex, "dump": consoleDump.hex,
                                                            "withdraw": true, "word": "person",
                                                            "quote": "the person: wrong board"]))
        }
    }

    /// §20.2 case 11: two held dumps of two boards, one published module found
    /// in both by the walk — two walk sources and two firmware; a create on the
    /// first dump merges into its source, which then holds both ways.
    func testACreateOnAModuleWalkedInTwoBoardsKeepsBothWays() async throws {
        let m = try publish("M")
        _ = await host.catalogStatesNow()
        let first = digest("board 1"), second = digest("board 2")
        try await host.describeCatalogDump(first, file: nil, CatalogDescription(board: "NM-D562", profile: .uefi),
                                           by: "admin")
        try await host.describeCatalogDump(second, file: nil, CatalogDescription(board: "LA-L181P", profile: .uefi),
                                           by: "admin")
        _ = await host.catalogHold([first, second], walk: 1)
        let findsFirst = CatalogFinds(dump: first, profile: .uefi, walk: 1,
                                      entries: [CatalogEntry(module: m, name: "M", kind: "PE32")])
        _ = try await host.catalogWalked(composition(first, ["M"]), finds: findsFirst)
        let findsSecond = CatalogFinds(dump: second, profile: .uefi, walk: 1,
                                       entries: [CatalogEntry(module: m, name: "M", kind: "PE32")])
        _ = try await host.catalogWalked(composition(second, ["M"]), finds: findsSecond)
        let book = try store.catalogBook()
        XCTAssertEqual(book.sources(of: m).count, 2, "one walk source in each dump")
        XCTAssertTrue(book.sources(of: m).allSatisfy { $0.ways.contains(CatalogSource.byWalk) }, "both are walk sources")
        XCTAssertEqual(book.firmware(of: m).count, 2, "two boards, two firmware")
        _ = await host.recordCatalogSource(module: m, isEC: false, origin: CatalogOrigin(dump: first))
        let after = try store.catalogBook()
        XCTAssertEqual(after.sources(of: m).count, 2, "the create merges into the first's source")
        let source = try XCTUnwrap(after.source(m, first))
        XCTAssertEqual(Set(source.ways), Set([CatalogSource.byCreate, CatalogSource.byWalk]),
                       "the first's ways hold both create and walk")
    }

    /// §20.2 case 17: a dump the server no longer holds keeps the sources and
    /// links it gave and gives none to a module published afterwards — its hold
    /// and its index are gone with the removal.
    func testARemovedDumpKeepsItsSourcesAndGivesNoneAfterwards() async throws {
        let a = try publish("A")
        _ = await host.catalogStatesNow()
        let dump = digest("dump-17")
        let m = digest("M")
        let held = await host.catalogHold([dump], walk: 1)
        XCTAssertEqual(held, [dump], "no finds kept yet")
        // Describing the dump turns the walk's find of A into a link (a firmware),
        // so the links-stay half of the case is covered as well as the sources.
        try await host.describeCatalogDump(dump, file: nil, CatalogDescription(board: "NM-D562", profile: .uefi),
                                           by: "admin")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1, entries: [
            CatalogEntry(module: m, name: "M", kind: "PE32"),
            CatalogEntry(module: a, name: "A", kind: "PE32"),
        ])
        let walked = try await host.catalogWalked(composition(dump, ["M", "A"]), finds: finds)
        XCTAssertEqual(walked.found, 1, "only A is of the store")
        XCTAssertNotNil(try store.catalogBook().source(a, dump), "A got its walk source while held")
        XCTAssertNil(try store.catalogBook().source(m, dump), "M is not of the store yet")
        _ = await host.catalogHold([], walk: 1)
        _ = try publish("M")
        await host.catalogFindSources(of: m)
        let after = try store.catalogBook()
        XCTAssertNil(after.source(m, dump), "the removed dump gives M no source")
        XCTAssertNotNil(after.source(a, dump), "the source given before the removal stays")
        XCTAssertNotNil(after.source(a, dump)?.firmware, "the link given before the removal stays too")
        XCTAssertEqual(after.firmware(of: a).count, 1, "A still stands under exactly that one firmware")
    }

    /// C4: a module published behind the host — its analysis written straight
    /// into the store, with no catalogue answer and no catalogFindSources —
    /// gets its walk source from the kept finds when the dump is held again.
    func testAModulePublishedBehindTheHostGetsItsSourceFromTheNextHold() async throws {
        let p = digest("P")
        let dump = digest("dump-behind")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1,
                                 entries: [CatalogEntry(module: p, name: "P", kind: "PE32")])
        _ = await host.catalogHold([dump], walk: 1)
        let walked = try await host.catalogWalked(composition(dump, ["P"]), finds: finds)
        XCTAssertEqual(walked.found, 0, "P has no revision yet")
        XCTAssertNil(try store.catalogBook().source(p, dump))
        // P is published behind the host: the analysis is in the store, but
        // the catalogue has not answered and no source was sought for P.
        _ = try publish("P")
        // Holding the dump again reads the kept finds and gives P its source.
        let heldAgain = await host.catalogHold([dump], walk: 1)
        XCTAssertEqual(heldAgain, [], "the finds are kept")
        XCTAssertEqual(try store.catalogBook().source(p, dump)?.ways, ["walk"],
                       "the next hold gives the module published behind the host its walk source")
    }

    /// C4: a start-up walk before any catalogue answer — a fresh host whose
    /// catalogStates was never filled — still gives a published module its
    /// source, because "of the store" is read from the store, not the cache.
    func testAStartupWalkBeforeAnyCatalogueAnswerGivesThePublishedModuleItsSource() async throws {
        let m = try publish("M")
        // No catalogStatesNow and no catalogFindSources: the host's catalogue
        // cache is empty, as it is before the first catalogue answer.
        let dump = digest("dump-startup")
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1,
                                 entries: [CatalogEntry(module: m, name: "M", kind: "PE32")])
        _ = await host.catalogHold([dump], walk: 1)
        let walked = try await host.catalogWalked(composition(dump, ["M"]), finds: finds)
        XCTAssertEqual(walked.found, 1, "M is of the store, read from the store itself")
        XCTAssertEqual(try store.catalogBook().source(m, dump)?.ways, ["walk"])
    }

    /// C4: a dump walked while it is not held writes nothing at all — neither
    /// its finds nor its composition — the held check comes before any write.
    func testAWalkOfADumpNotHeldWritesNeitherFindsNorComposition() async throws {
        let m = digest("M")
        let dump = digest("dump-removed")
        // The dump is not held: the hold set is empty.
        _ = await host.catalogHold([], walk: 1)
        let finds = CatalogFinds(dump: dump, profile: .uefi, walk: 1,
                                 entries: [CatalogEntry(module: m, name: "M", kind: "PE32")])
        let walked = try await host.catalogWalked(composition(dump, ["M"]), finds: finds)
        XCTAssertEqual(walked.found, 0)
        XCTAssertEqual(walked.new, 0)
        XCTAssertNil(try store.finds(of: dump, walk: 1), "the finds are not kept for a dump not held")
        XCTAssertNil(try store.composition(of: dump, walk: 1), "nor the composition")
    }
}
