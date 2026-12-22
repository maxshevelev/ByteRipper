import XCTest
@testable import CodeAnalysis

/// The catalogue's answer (TOOL_CONTRACTS §20, cases 1–6 and 8–11; case 7,
/// the pages, is the tool's): records, compositions and published modules
/// made in the test.
final class CatalogAnswerTests: XCTestCase {
    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }

    private func entry(_ module: String, at path: String, kind: String = "PEIM") -> CatalogEntry {
        CatalogEntry(module: digest(module), name: module, kind: kind, path: ["Volume", path])
    }

    private func composition(_ dump: String, _ entries: [CatalogEntry], profile: CatalogProfile = .uefi)
        -> (SHA256Digest, CatalogComposition) {
        (digest(dump), CatalogComposition(dump: digest(dump), profile: profile, walk: 1, entries: entries))
    }

    private func state(_ name: String, _ readiness: ReviewProgress, rev: Int = 1) -> CatalogModuleState {
        CatalogModuleState(name: name, readiness: readiness, revision: rev)
    }

    /// Two devices, one firmware each; a dump of no device; module U in no
    /// composition.
    private func source(computing: Set<SHA256Digest> = []) throws -> CatalogSource {
        var book = CatalogBook()
        let acer = try book.addDevice(vendor: "Acer", model: "Aspire 7", board: "NM-D562")
        let getac = try book.addDevice(vendor: "Getac", model: "V110")
        for dump in ["acer-1", "acer-2", "getac", "loose", "ec-cut"] {
            book.record(dump: digest(dump), file: dump + ".bin",
                        cut: dump == "ec-cut" ? CatalogCut(from: digest("acer-1"), offset: 0x7F0000, size: 0x10000) : nil)
        }
        let bios = try book.addFirmware(for: digest("acer-1"), version: "1.20", profile: .uefi, chip: nil, devices: [acer.id])
        try book.give(digest("acer-2"), to: bios.id)
        try book.addFirmware(for: digest("getac"), version: nil, profile: .uefi, chip: nil, devices: [getac.id])
        try book.addFirmware(for: digest("ec-cut"), version: "ITE 1.0", profile: .ec, chip: "IT8227E", devices: [acer.id])
        let compositions = Dictionary(uniqueKeysWithValues: [
            composition("acer-1", [entry("A", at: "1"), entry("B", at: "2"), entry("Hidden", at: "3")]),
            composition("acer-2", [entry("A", at: "1")]),
            composition("getac", [entry("G", at: "1")]),
            composition("ec-cut", [CatalogEntry(module: digest("EC"), name: "ITE 1.0", kind: "EC", offset: 0,
                                                extent: 0x200)], profile: .ec),
        ].filter { !computing.contains($0.0) })
        return CatalogSource(book: book, compositions: compositions, computing: computing, published: [
            digest("A"): state("A", .complete), digest("B"): state("B", .partial, rev: 4),
            digest("G"): state("G", .mechanical), digest("EC"): state("ITE 1.0", .partial),
            digest("U"): state("Orphan", .mechanical),
        ])
    }

    /// Case 1, and case 5: a firmware with no version stands by its dump's name.
    func testEveryDeviceWithItsFirmwareAndCounts() throws {
        let answer = CatalogAnswer(try source())
        let devices = answer.devices()
        XCTAssertEqual(devices.map(\.model), ["Aspire 7", "V110"])
        let acer = devices[0]
        XCTAssertEqual(acer.firmware.map(\.version), ["1.20", "ITE 1.0"])
        XCTAssertEqual(acer.firmware[0].counts, CatalogAnswer.Counts(mechanical: 0, partial: 1, complete: 1))
        XCTAssertNil(acer.firmware[0].modules, "the modules come with device or firmware")
        XCTAssertNil(devices[1].firmware[0].version)
        XCTAssertEqual(devices[1].firmware[0].file, "getac.bin")
        XCTAssertEqual(answer.deviceNotSet().map(\.file), ["loose.bin"])
        XCTAssertEqual(answer.sourceUnknown().map(\.name), ["Orphan"])
    }

    /// Case 2 and case 8: two dumps of one firmware; an unpublished image is
    /// never listed.
    func testAFirmwareOfTwoDumpsSaysWhichHoldsWhat() throws {
        let answer = CatalogAnswer(try source())
        let bios = try XCTUnwrap(try answer.device("dev1").firmware.first)
        XCTAssertEqual(bios.modules?.map(\.name), ["A", "B"])
        XCTAssertEqual(bios.modules?.first?.dumps.count, 2)
        XCTAssertEqual(bios.modules?.last?.dumps, [digest("acer-1")])
        XCTAssertEqual(bios.modules?.last?.revision, 4)
        let dumps = try XCTUnwrap(try answer.firmware(bios.id).dumps)
        XCTAssertEqual(dumps.first { $0.sha256 == digest("acer-1") }?.differs, [])
        XCTAssertEqual(dumps.first { $0.sha256 == digest("acer-2") }?.differs, [CatalogDifference(module: digest("B"))],
                       "Hidden is unpublished: acer-2 lacks only B")
    }

    /// Case 3: a firmware with no published module is listed, empty.
    func testAFirmwareWithNoPublishedModuleIsListedEmpty() throws {
        var source = try source()
        source.published[digest("G")] = nil
        let getac = try XCTUnwrap(try CatalogAnswer(source).device("dev2").firmware.first)
        XCTAssertEqual(getac.counts, CatalogAnswer.Counts())
        XCTAssertEqual(getac.modules, [])
    }

    /// Case 4: a module in two firmware of two devices, by a unique prefix
    /// too; a module in none.
    func testAModuleNamesEveryFirmwareItIsIn() throws {
        var source = try source()
        source.compositions[digest("getac")]?.entries.append(entry("A", at: "9"))
        let answer = CatalogAnswer(source)
        let found = try answer.module(String(digest("A").hex.prefix(12)))
        XCTAssertEqual(found.module, digest("A"))
        XCTAssertEqual(found.firmware?.map(\.devices), [["dev1"], ["dev2"]])
        XCTAssertNil(try answer.module(digest("U").hex).firmware, "source unknown")
    }

    /// Case 6, the refusals this layer makes.
    func testTheRefusals() throws {
        let answer = CatalogAnswer(try source())
        XCTAssertThrowsError(try answer.device("dev99")) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, .noDevice) }
        XCTAssertThrowsError(try answer.firmware("fw99")) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, .noFirmware) }
        XCTAssertThrowsError(try answer.module("xyz")) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, .badModule) }
        XCTAssertThrowsError(try answer.module(digest("nothing").hex)) {
            XCTAssertEqual($0 as? CatalogAnswer.Refusal, .noModule)
        }
        XCTAssertThrowsError(try answer.module("")) { XCTAssertEqual($0 as? CatalogAnswer.Refusal, .badModule) }
        XCTAssertEqual(CatalogAnswer.Refusal.computing.code, "catalogue_computing")
    }

    /// Case 9: an EC cut from a BIOS image names the BIOS dump and the offset.
    func testAnECCutNamesWhereItWasCutFrom() throws {
        let answer = CatalogAnswer(try source())
        let ec = try XCTUnwrap(try answer.device("dev1").firmware.first { $0.profile == .ec })
        let dump = try XCTUnwrap(try answer.firmware(ec.id).dumps?.first)
        XCTAssertEqual(dump.from, CatalogAnswer.Origin(sha256: digest("acer-1"), file: "acer-1.bin", offset: 0x7F0000))
        XCTAssertEqual(ec.modules?.first?.places.first?.extent, 0x200)
    }

    /// Case 10: the readiness is what `reviewProgress` gives the manifest.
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
    }

    /// Case 11: a dump being read leaves the rest answered.
    func testADumpBeingReadLeavesTheRestAnswered() throws {
        let answer = CatalogAnswer(try source(computing: [digest("acer-2")]))
        XCTAssertEqual(answer.computing().map(\.file), ["acer-2.bin"])
        XCTAssertEqual(answer.devices().count, 2)
        XCTAssertEqual(answer.sourceUnknown(), [], "a dump being read may hold any module")
        let acer = try answer.device("dev1").firmware
        XCTAssertThrowsError(try answer.firmware(acer[0].id)) {
            XCTAssertEqual($0 as? CatalogAnswer.Refusal, .computing)
        }
        XCTAssertThrowsError(try answer.module(digest("A").hex)) {
            XCTAssertEqual($0 as? CatalogAnswer.Refusal, .computing)
        }
        XCTAssertEqual(try answer.firmware(acer[1].id).version, "ITE 1.0")
    }

    /// A dump given devices and no firmware stands as "version not set", one
    /// per dump (CATALOG C3).
    func testADumpWithADeviceAndNoFirmwareStandsByItsName() throws {
        var source = try source()
        try source.book.setDevices(["dev2"], of: digest("loose"))
        let answer = CatalogAnswer(source)
        let getac = try answer.device("dev2")
        XCTAssertEqual(getac.firmware.map(\.file), ["getac.bin", "loose.bin"])
        XCTAssertEqual(getac.firmware.last?.id, "dump:" + digest("loose").hex)
        XCTAssertEqual(answer.deviceNotSet(), [])
    }
}
