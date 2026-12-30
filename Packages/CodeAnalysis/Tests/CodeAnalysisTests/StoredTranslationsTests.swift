import XCTest
@testable import CodeAnalysis

/// The translations' records in the store (L10N-1, L10N-3, L10N-5, L10N-8 and
/// L10N-17): one file a module, the English read from the newest analysis,
/// what a collection keeps and drops, and a record nobody can read.
final class StoredTranslationsTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private let module = SHA256Digest(data: Data("module".utf8))
    private let writer = TranslationAuthor(name: "Translator", at: "1")
    private let first = "# Fan\n\nDrives the fan.\n", second = "# Fan\n\nDrives both fans.\n"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Translations-\(UUID().uuidString)")
        store = try ContentStore(root: directory)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    @discardableResult
    private func publish(_ text: String, rev: Int, _ module: SHA256Digest? = nil) throws -> SHA256Digest {
        let object = try store.putObject(Data(text.utf8))
        let artifact = Data(#"{"functions":[{"entry":"0x10","name":"Entry","c":"void Entry(void) {}"}],"types":[]}"#.utf8)
        _ = try store.putAnalysis(module: ModuleIdentity(sha256: module ?? self.module, size: 6, name: "Fan"),
                                  recipe: AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java"),
                                  artifact: artifact, reading: AnalysisReading(rev: rev, description: object), replace: true)
        return object
    }

    private func write(_ text: String, dryRun: Bool = false) throws {
        _ = try store.changeTranslation(of: module, language: "ru", dryRun: dryRun) { translation, english in
            let english = try english()
            return try translation.write(section: "summary", text: text, source: english.sections["summary"]!.digest,
                                         base: translation.draft?.textDigest, english: english, by: self.writer)
        }
    }

    func testAWriteIsOneFileAndADryRunNone() throws {
        try publish(first, rev: 1)
        try write("# Fan\n\nУправляет вентилятором.", dryRun: true)
        XCTAssertNil(try store.translations(of: module))
        try write("# Fan\n\nУправляет вентилятором.")
        XCTAssertEqual(store.translatedModules(), [module])
        XCTAssertEqual(try store.translations(of: module)?.languages["ru"]?.draft?.sections["summary"]?.text, "# Fan\n\nУправляет вентилятором.\n")
        _ = try store.changeTranslation(of: module, language: "ru") { translation, _ in
            try translation.deleteDraft(text: translation.draft!.textDigest)
        }
        XCTAssertEqual(store.translatedModules(), [], "nothing left: no record")
    }

    func testAModuleWithNoDescriptionIsRefused() throws {
        XCTAssertThrowsError(try write("# Fan\n\nx")) { XCTAssertEqual(($0 as? TranslationRefusal)?.code, .noDescription) }
    }

    /// The English a section was read in stays for as long as the section.
    func testACollectionKeepsTheEnglishAndDropsAStrayRecord() throws {
        let earlier = try publish(first, rev: 1)
        try write("# Fan\n\nУправляет вентилятором.")
        try publish(second, rev: 2)
        _ = try store.collectGarbage(dryRun: false)
        XCTAssertTrue(store.hasObject(earlier))
        XCTAssertEqual(store.verify(), [])
        XCTAssertEqual(store.remarks(), [])
        try FileManager.default.removeItem(at: store.objectURL(earlier))
        XCTAssertEqual(store.verify(), [], "an older build collected it: no damage")
        XCTAssertEqual(store.remarks().count, 1)

        try FileManager.default.removeItem(at: store.analysesURL.appendingPathComponent(module.hex))
        let history = store.reviewsURL.appendingPathComponent(module.hex)
        if !FileManager.default.fileExists(atPath: history.path) {
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        }
        _ = try store.collectGarbage(dryRun: false)
        XCTAssertEqual(store.translatedModules(), [module], "a history is left")
        try FileManager.default.removeItem(at: history)
        _ = try store.collectGarbage(dryRun: true)
        XCTAssertEqual(store.translatedModules(), [module])
        _ = try store.collectGarbage(dryRun: false)
        XCTAssertEqual(store.translatedModules(), [])
    }

    func testARecordNobodyCanReadStopsAWriteAndACollection() throws {
        try publish(first, rev: 1)
        try write("# Fan\n\nУправляет вентилятором.")
        let url = store.translationsURL.appendingPathComponent("\(module.hex).json")
        let newer = String(decoding: try Data(contentsOf: url), as: UTF8.self).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try Data(newer.utf8).write(to: url)
        func unreadable(_ body: () throws -> Void, line: UInt = #line) {
            XCTAssertThrowsError(try body(), line: line) {
                guard case CodeAnalysisError.storeUnreadable = $0 else { return XCTFail("\($0)", line: line) }
            }
        }
        unreadable { try self.write("# Fan\n\nДругое.") }
        unreadable { _ = try self.store.collectGarbage(dryRun: false) }
        XCTAssertEqual(store.verify().count, 1)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), newer, "left as it was")
    }
}
