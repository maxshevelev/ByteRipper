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

    private func served(_ text: String?) -> ServedTranslations {
        var answer = ServedTranslations(module: module)
        guard let text else { return answer }
        let digest = SHA256Digest(data: Data(text.utf8))
        answer.languages["ru"] = .init(textDigest: DescriptionSections.digest(of: ["summary": digest]), confirmedAt: "1",
                                       sections: ["summary": .init(source: digest, text: text)])
        return answer
    }

    /// An answer that was on its way while its translation was taken from the
    /// readers, or another confirmed, is not shown; one newer than the list is.
    func testALateAnswerIsNotShown() throws {
        for (now, shown) in [(nil, nil), ("New.", "New."), ("Old.", "Old.")] as [(String?, String?)] {
            let root = directory.appendingPathComponent(now ?? "none")
            var copy = try ContentStore(root: root)
            copy.mirrorsOffline = true
            try copy.mirrorTranslations(.init(modules: [served("Old.")]))
            let asked = Counter(), lists = copy, after = ServedStoreProtocol.Translations(modules: now == nil ? [] : [served(now)])
            let answers = [served("Old."), served(now)]
            copy.partSource = .init(root: { _ in nil }, files: { _ in [:] }, translations: { _ in
                let turn = asked.next()
                if turn == 0 { try lists.mirrorTranslations(after) }
                return answers[min(turn, 1)]
            })
            XCTAssertEqual(try copy.confirmedTranslations(of: module)["ru"]?.sections["summary"]?.text, shown)
        }
        var copy = try ContentStore(root: directory.appendingPathComponent("behind"))
        copy.mirrorsOffline = true
        try copy.mirrorTranslations(.init(modules: [served("Old.")]))
        let newer = served("New.")
        copy.partSource = .init(root: { _ in nil }, files: { _ in [:] }, translations: { _ in newer })
        XCTAssertEqual(try copy.confirmedTranslations(of: module), newer.languages, "the list is the one behind")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = -1
        func next() -> Int { lock.withLock { count += 1; return count } }
    }
}
