import XCTest
@testable import CodeAnalysis

/// The catalogue's answer (TOOL_CONTRACTS §20, cases 1–6, 8 and 9; case 7,
/// the pages, is the tool's): a book and module states made in the test.
final class CatalogAnswerTests: XCTestCase {
    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }
    private let word = CatalogWord(by: .console, account: "admin")

    private func state(_ name: String, _ readiness: ReviewProgress, rev: Int = 1, kind: String = "PEIM")
        -> CatalogModuleState {
        CatalogModuleState(name: name, kind: kind, readiness: readiness, revision: rev)
    }

    /// One board in two models, a firmware each; a proposal; module U linked
    /// nowhere; module H linked but not published.
    private func fixture() throws -> (book: CatalogBook, published: [SHA256Digest: CatalogModuleState],
                                      legion: CatalogFirmware, ideapad: CatalogFirmware) {
        var book = CatalogBook()
        let legion5 = try book.addDevice(vendor: "Lenovo", model: "Legion 5", board: "NM-D562")
        let ideapad = try book.addDevice(vendor: "Lenovo", model: "IdeaPad Gaming 3", board: "NM-D562")
        let bios = try book.addFirmware(version: "HHCN31WW", profile: .uefi, devices: [legion5.id])
        let other = try book.addFirmware(version: "H3CN20WW", profile: .uefi, devices: [ideapad.id])
        try book.link(digest("A"), isEC: false, to: .firmware(bios.id), word: word)
        try book.link(digest("B"), isEC: false, to: .firmware(bios.id), word: word)
        try book.link(digest("H"), isEC: false, to: .firmware(bios.id), word: word)
        try book.link(digest("A"), isEC: false, to: .firmware(other.id), word: word)
        book.propose(digest("P"), to: bios.id, why: .sameBytes)
        book.propose(digest("Q"), to: other.id, why: .createdFrom)
        return (book, [
            digest("A"): state("A", .complete), digest("B"): state("B", .partial, rev: 4),
            digest("P"): state("P", .mechanical), digest("U"): state("Orphan", .mechanical),
        ], bios, other)
    }

    /// Case 1.
    func testEveryDeviceWithItsFirmwareAndCounts() throws {
        let (book, published, _, _) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        let devices = answer.devices()
        XCTAssertEqual(devices.map(\.model), ["IdeaPad Gaming 3", "Legion 5"])
        XCTAssertEqual(devices.map(\.board), ["NM-D562", "NM-D562"])
        let legion = devices[1].firmware[0]
        XCTAssertEqual(legion.counts, CatalogAnswer.Counts(partial: 1, complete: 1), "H is not published")
        XCTAssertNil(legion.modules, "the modules come with device or firmware")
        XCTAssertEqual(answer.notLinked().map(\.name), ["Orphan", "P"])
        XCTAssertEqual(answer.notLinked().last?.proposals, 1)
        XCTAssertEqual(answer.proposals().map(\.name), ["P"], "Q is not published: it waits")
    }

    /// Case 2 and case 8: only confirmed, published modules stand under a
    /// firmware.
    func testAFirmwaresModulesAreItsConfirmedPublishedOnes() throws {
        let (book, published, bios, _) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        let firmware = try answer.firmware(bios.id)
        XCTAssertEqual(firmware.modules?.map(\.name), ["A", "B"])
        XCTAssertEqual(firmware.modules?.last?.revision, 4)
        XCTAssertEqual(try answer.device(bios.devices[0]).firmware.first?.modules?.count, 2)
    }

    /// Case 3.
    func testAFirmwareWithNoConfirmedModuleIsListedEmpty() throws {
        var (book, published, _, _) = try fixture()
        let device = try book.addDevice(vendor: "Getac", model: "V110", board: "V110")
        let empty = try book.addFirmware(version: "R1.12", profile: .uefi, devices: [device.id])
        book.propose(digest("P"), to: empty.id, why: .sameBytes)
        published[digest("P")] = state("P", .mechanical)
        let firmware = try CatalogAnswer(book: book, published: published).firmware(empty.id)
        XCTAssertEqual(firmware.counts, CatalogAnswer.Counts())
        XCTAssertEqual(firmware.modules, [])
    }

    /// Case 4.
    func testAModulesLinks() throws {
        let (book, published, bios, other) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        let found = try answer.module(String(digest("A").hex.prefix(10)))
        XCTAssertEqual(found.module, digest("A"))
        XCTAssertEqual(found.links.map(\.firmware.id), [bios.id, other.id])
        XCTAssertTrue(found.links.allSatisfy { $0.confirmed && $0.by == .console })
        let proposed = try answer.module(digest("P").hex)
        XCTAssertEqual(proposed.links.map(\.confirmed), [false])
        XCTAssertEqual(proposed.links.first?.why, .sameBytes)
        XCTAssertNil(proposed.links.first?.by)
        XCTAssertTrue(answer.notLinked().contains { $0.module == digest("P") })
    }

    /// Case 5: two instances of one device.
    func testInstancesAreNamedByProfileAndNumbered() throws {
        var book = CatalogBook()
        let device = try book.addDevice(vendor: "Lenovo", board: "NM-D711")
        let one = try book.addFirmware(version: nil, profile: .ec, devices: [device.id])
        let two = try book.addFirmware(version: nil, profile: .ec, devices: [device.id])
        let bios = try book.addFirmware(version: nil, profile: .uefi, devices: [device.id])
        let answer = CatalogAnswer(book: book, published: [:])
        XCTAssertEqual(try answer.firmware(one.id).instance, "EC dump 1")
        XCTAssertEqual(try answer.firmware(two.id).instance, "EC dump 2")
        XCTAssertEqual(try answer.firmware(bios.id).instance, "BIOS dump")
        XCTAssertNil(try answer.firmware(two.id).version)
        XCTAssertNil(answer.devices().first?.model, "a model not known")
    }

    /// Case 6, the refusals this layer makes.
    func testTheRefusals() throws {
        let (book, published, _, _) = try fixture()
        let answer = CatalogAnswer(book: book, published: published)
        func refused(_ expected: CatalogAnswer.Refusal, _ body: () throws -> Void) {
            XCTAssertThrowsError(try body()) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, expected) }
        }
        refused(.noDevice) { _ = try answer.device("dev99") }
        refused(.noFirmware) { _ = try answer.firmware("fw99") }
        refused(.badModule) { _ = try answer.module("xyz") }
        refused(.badModule) { _ = try answer.module("") }
        refused(.noModule) { _ = try answer.module(digest("nothing").hex) }
        refused(.noModule) { _ = try answer.module(digest("H").hex) }
    }

    /// Case 9: the readiness is what `reviewProgress` gives the manifest.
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
