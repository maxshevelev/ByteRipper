import XCTest
@testable import CodeAnalysis

/// The catalogue's answer (TOOL_CONTRACTS §20, cases 1–6 and 8; case 7, the
/// pages, is the tool's): a book and module states made in the test.
final class CatalogAnswerTests: XCTestCase {
    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }
    private let admin = CatalogWord(by: .console, account: "admin")

    private func state(_ name: String, _ readiness: ReviewProgress, rev: Int = 1, kind: String = "PEIM")
        -> CatalogModuleState {
        CatalogModuleState(name: name, kind: kind, readiness: readiness, revision: rev)
    }

    private func describe(_ book: inout CatalogBook, _ dump: SHA256Digest, model: String?, version: String?,
                          board: String = "NM-D562") throws {
        book.record(dump: dump, file: "\(model ?? "dump").bin")
        try book.describe(dump: dump, CatalogDescription(board: board, vendor: "Lenovo", model: model,
                                                          version: version, profile: .uefi), word: admin)
    }

    /// One board in two models, a firmware each. A in both; B in Legion's; H
    /// in Legion's but not published; U and S published with no link, S made
    /// from an undescribed dump.
    private func fixture() throws -> (book: CatalogBook, published: [SHA256Digest: CatalogModuleState],
                                      legion: String, ideapad: String) {
        var book = CatalogBook()
        try describe(&book, digest("legion"), model: "Legion 5", version: "HHCN31WW")
        try describe(&book, digest("ideapad"), model: "IdeaPad Gaming 3", version: "H3CN20WW")
        for module in ["A", "B", "H"] { book.made(digest(module), isEC: false, from: digest("legion"), cut: false) }
        book.made(digest("A"), isEC: false, from: digest("ideapad"), cut: false)
        book.made(digest("S"), isEC: false, from: digest("undescribed"), cut: false)
        return (book, [
            digest("A"): state("A", .complete), digest("B"): state("B", .partial, rev: 4),
            digest("U"): state("Orphan", .mechanical), digest("S"): state("S", .partial),
        ], try XCTUnwrap(book.dump(digest("legion"))?.firmware), try XCTUnwrap(book.dump(digest("ideapad"))?.firmware))
    }

    /// Case 1, and 1a: a board whose firmware differ by model splits into
    /// "board (model)" nodes, with counts; every published module with no
    /// link under "Unknown".
    func testABoardSplitsByModelAndTheUnknown() throws {
        let (book, published, _, _) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        let boards = answer.boards()
        XCTAssertEqual(boards.map(\.title), ["NM-D562 (IdeaPad Gaming 3)", "NM-D562 (Legion 5)"])
        let legion = boards[1].firmware[0]
        XCTAssertEqual(legion.counts, CatalogAnswer.Counts(partial: 1, complete: 1), "H is not published")
        XCTAssertNil(legion.modules, "the modules come with board or firmware")
        XCTAssertEqual(answer.unknown().map(\.module.name), ["Orphan", "S"])
        XCTAssertEqual(answer.unknown().map(\.hasSource), [false, true])
        XCTAssertEqual(answer.unknownCounts(), CatalogAnswer.Counts(mechanical: 1, partial: 1))
    }

    /// Every published module is listed once somewhere: under its firmware
    /// or under "Unknown".
    func testEveryPublishedModuleIsListed() throws {
        let (book, published, _, _) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        var seen = Set(answer.unknown().map(\.module.module))
        for node in answer.boards() {
            for firmware in try answer.board(node.id).firmware { seen.formUnion(firmware.modules?.map(\.module) ?? []) }
        }
        XCTAssertEqual(seen, Set(published.keys))
    }

    /// Case 2: a firmware's modules; one module under two firmware.
    func testAFirmwaresModulesAreItsPublishedOnes() throws {
        let (book, published, legion, ideapad) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        XCTAssertEqual(try answer.firmware(legion).modules?.map(\.name), ["A", "B"])
        XCTAssertEqual(try answer.firmware(legion).modules?.last?.revision, 4)
        XCTAssertEqual(try answer.firmware(ideapad).modules?.map(\.name), ["A"])
    }

    /// Case 3: a firmware whose only module is not published is not listed,
    /// and its board node with it.
    func testNoFirmwareIsEmpty() throws {
        var (book, published, _, _) = try fixture()
        try describe(&book, digest("getac"), model: "V110", version: "R1.12", board: "GETAC-V110")
        book.made(digest("hidden"), isEC: false, from: digest("getac"), cut: false)
        let hidden = try XCTUnwrap(book.dump(digest("getac"))?.firmware)
        let answer = CatalogAnswer(book: book, published: published)
        XCTAssertFalse(answer.boards().contains { $0.board == "GETAC-V110" })
        XCTAssertThrowsError(try answer.firmware(hidden)) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, .noFirmware) }
        published[digest("hidden")] = state("hidden", .mechanical)
        XCTAssertEqual(try CatalogAnswer(book: book, published: published).firmware(hidden).id, hidden,
                       "it comes back with the same id")
    }

    /// Case 4: a module's links and sources; one not published has sources
    /// and no links.
    func testAModulesLinksAndSources() throws {
        let (book, published, legion, ideapad) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        let found = try answer.module(String(digest("A").hex.prefix(10)))
        XCTAssertEqual(found.module, digest("A"))
        XCTAssertEqual(found.links.map(\.firmware.id), [legion, ideapad])
        XCTAssertTrue(found.links.allSatisfy { $0.word?.by == .console })
        XCTAssertEqual(found.sources.map(\.file), ["Legion 5.bin", "IdeaPad Gaming 3.bin"])
        let unpublished = try answer.module(digest("H").hex)
        XCTAssertTrue(unpublished.links.isEmpty)
        XCTAssertEqual(unpublished.sources.first?.firmware?.id, legion)
    }

    /// Case 5: instances named by profile and numbered on their board node;
    /// a second EC build "Not identified", `identify` true. A board with one
    /// model, or with a firmware of no model, is the board's own node.
    func testInstancesAndTheBoardsOwnNode() throws {
        var book = CatalogBook()
        let word = CatalogWord(by: .agentPerson, quote: "the person: NM-D711")
        let ec = CatalogDeviceSpec(board: "NM-D711", vendor: "Lenovo", model: "LOQ 15")
        var published: [SHA256Digest: CatalogModuleState] = [:]
        for (module, dump) in [("EC 1", "chip 1"), ("EC 2", "chip 2")] {
            book.made(digest(module), isEC: true, from: digest(dump), cut: false)
            try book.name(digest(module), isEC: true, dump: nil, to: .device(ec), word: word)
            published[digest(module)] = state(module, .mechanical, kind: "EC")
        }
        for (module, dump) in [("Bios 1", "flash 1"), ("Bios 2", "flash 2")] {
            book.made(digest(module), isEC: false, from: digest(dump), cut: false)
            try book.name(digest(module), isEC: false, dump: nil, to: .device(CatalogDeviceSpec(board: "NM-D711")),
                          word: word)
            published[digest(module)] = state(module, .mechanical)
        }
        let answer = CatalogAnswer(book: book, published: published)
        XCTAssertEqual(answer.boards().map(\.title), ["NM-D711"], "one model and no model: the board's own node")
        let firmware = try answer.board(answer.boards()[0].id).firmware
        XCTAssertEqual(firmware.map(\.instance), ["BIOS dump 1", "BIOS dump 2", "EC dump", "Not identified"])
        XCTAssertEqual(firmware.map(\.identify), [false, false, false, true])
        XCTAssertTrue(firmware.allSatisfy { $0.version == nil })
    }

    /// A board split by model keeps its no-model firmware on its own node,
    /// first; a conflict names the other firmware.
    func testASplitBoardKeepsItsOwnNodeAndShowsConflicts() throws {
        var (book, published, _, _) = try fixture()
        try describe(&book, digest("no model"), model: nil, version: "HHCN30WW")
        book.made(digest("C"), isEC: false, from: digest("no model"), cut: false)
        published[digest("C")] = state("C", .mechanical)
        book.setComposition(of: digest("legion"), walk: 1, fingerprint: digest("set 1"))
        book.setComposition(of: digest("legion again"), walk: 1, fingerprint: digest("set 1 damaged"))
        try describe(&book, digest("legion again"), model: "Legion 5", version: "HHCN31WW")
        book.made(digest("D"), isEC: false, from: digest("legion again"), cut: false)
        published[digest("D")] = state("D", .mechanical)
        let answer = CatalogAnswer(book: book, published: published)
        XCTAssertEqual(answer.boards().map(\.title),
                       ["NM-D562", "NM-D562 (IdeaPad Gaming 3)", "NM-D562 (Legion 5)"])
        XCTAssertEqual(answer.boards()[0].firmware.map(\.version), ["HHCN30WW"])
        let legion = answer.boards()[2].firmware
        XCTAssertEqual(legion.map(\.version), ["HHCN31WW", "HHCN31WW"], "one version, two compositions")
        XCTAssertEqual(legion[0].conflict, [legion[1].id])
        XCTAssertEqual(legion[1].conflict, [legion[0].id])
    }

    /// Case 6, the refusals this layer makes.
    func testTheRefusals() throws {
        let (book, published, _, _) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        func refused(_ expected: CatalogAnswer.Refusal, _ body: () throws -> Void) {
            XCTAssertThrowsError(try body()) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, expected) }
        }
        refused(.noBoardNode) { _ = try answer.board("board:nothing") }
        refused(.noFirmware) { _ = try answer.firmware("fw99") }
        refused(.badModule) { _ = try answer.module("xyz") }
        refused(.badModule) { _ = try answer.module("") }
        refused(.noModule) { _ = try answer.module(digest("nothing").hex) }
    }

    /// Case 8: the readiness is what `reviewProgress` gives the manifest.
    func testReadinessIsTheNavigatorsCircle() {
        let bytes = Data("module".utf8)
        func manifest(_ reading: AnalysisReading?, levels: [String: Int]) -> AnalysisManifest {
            AnalysisManifest(
                module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "EC", kind: "EC"),
                recipe: AnalysisRecipe(id: "code-v7-ghidra-12.1.2", exporter: 7, ghidra: "12.1.2", script: "ExportCode.java"),
                artifact: AnalysisArtifact(sha256: SHA256Digest(data: bytes), size: 1, mediaType: "application/json"),
                analyzedAt: "2026-12-22T00:00:00Z", stats: AnalysisStats(reviewLevels: levels, ungrouped: 0),
                reading: reading)
        }
        var records = Dictionary(uniqueKeysWithValues: AnalysisProfile.ecIteNds32.records.map { ($0.id, "complete") })
        let complete = manifest(AnalysisReading(rev: 3, description: digest("d"), profile: "ec-ite-nds32@3",
                                                records: records), levels: ["full": 2])
        records["gpio"] = "unanswered"
        let unanswered = manifest(AnalysisReading(rev: 3, description: digest("d"), profile: "ec-ite-nds32@3",
                                                  records: records), levels: ["full": 2])
        let none = manifest(nil, levels: [:])
        for manifest in [complete, unanswered, none] {
            XCTAssertEqual(CatalogModuleState(manifest: manifest).readiness, manifest.reviewProgress)
        }
        XCTAssertEqual([complete, unanswered, none].map { CatalogModuleState(manifest: $0).readiness.catalogName },
                       ["complete", "partial", "mechanical"])
        XCTAssertEqual(CatalogModuleState(manifest: complete).revision, 3)
        XCTAssertEqual(CatalogModuleState(manifest: complete).kind, "EC")
    }
}
