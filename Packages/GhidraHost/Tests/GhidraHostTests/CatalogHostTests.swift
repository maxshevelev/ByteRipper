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
}
