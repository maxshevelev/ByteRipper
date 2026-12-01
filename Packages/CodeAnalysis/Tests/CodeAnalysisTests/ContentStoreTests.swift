import Foundation
import XCTest
@testable import CodeAnalysis

/// The local CAS: objects by hash, analyses by module and recipe, references
/// and collection, and a bundle from the Python side.
final class ContentStoreTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodeAnalysisTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Helpers

    private func artifact(functions: Int = 1) -> Data {
        let functions = (0..<functions).map { index in
            ["entry": String(format: "0x%X", index),
             "name": "FUN_\(index)",
             "instructions": [["address": String(format: "0x%X", index), "text": "RET"]]] as [String: Any]
        }
        let document: [String: Any] = [
            "script_version": 2,
            "ghidra": "12.1.2",
            "functions": functions,
            "strings": [],
            "post_codes": [],
            "status_code_calls": []
        ]
        return try! JSONSerialization.data(withJSONObject: document, options: .sortedKeys)
    }

    private func module(_ label: String = "module") -> ModuleIdentity {
        let data = Data(label.utf8)
        return ModuleIdentity(sha256: SHA256Digest(data: data), size: data.count,
                              name: label, kind: "TE",
                              language: "x86:LE:32:default", imageBase: "0x0")
    }

    private func recipe(_ id: String = "code-v2-ghidra-12.1.2") -> AnalysisRecipe {
        AnalysisRecipe(id: id, exporter: 2, ghidra: "12.1.2", script: "ExportCode.java")
    }

    // MARK: - Objects

    func testAnObjectIsItsHashAndADuplicatePutReturnsTheSame() throws {
        let first = try store.putObject(Data("hello".utf8))
        let second = try store.putObject(Data("hello".utf8))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, SHA256Digest(data: Data("hello".utf8)))
        XCTAssertEqual(try store.object(first), Data("hello".utf8))
    }

    func testACorruptObjectIsRefusedOnReadAndReported() throws {
        let digest = try store.putObject(Data("hello".utf8))
        try Data("HELLO".utf8).write(to: store.objectURL(digest))
        XCTAssertThrowsError(try store.object(digest))
        XCTAssertFalse(store.verify().isEmpty)
    }

    func testAPathThatIsNotADigestIsRefused() {
        XCTAssertNil(SHA256Digest(hex: "../../etc/passwd"))
        XCTAssertThrowsError(try store.refURL("../outside"))
    }

    // MARK: - Analyses

    func testAnAnalysisNamesItsModuleItsRecipeAndItsObject() throws {
        let data = artifact(functions: 3)
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: data)
        XCTAssertEqual(manifest.artifact.sha256, SHA256Digest(data: data))
        XCTAssertEqual(manifest.stats.functions, 3)
        XCTAssertEqual(manifest.stats.instructions, 3)
        XCTAssertEqual(try store.analysis(module: manifest.module.sha256,
                                          recipe: "code-v2-ghidra-12.1.2")?.artifact,
                       manifest.artifact)
        XCTAssertEqual(store.recipes(ofModule: manifest.module.sha256), ["code-v2-ghidra-12.1.2"])
    }

    func testTheSameRecipeWithAnotherArtifactIsRefusedUnlessReplaced() throws {
        let identity = module()
        let first = try store.putAnalysis(module: identity, recipe: recipe(), artifact: artifact(functions: 1))
        XCTAssertThrowsError(try store.putAnalysis(module: identity, recipe: recipe(),
                                                   artifact: artifact(functions: 2)))
        let replaced = try store.putAnalysis(module: identity, recipe: recipe(),
                                             artifact: artifact(functions: 2), replace: true)
        XCTAssertNotEqual(replaced.artifact.sha256, first.artifact.sha256)
        XCTAssertEqual(replaced.stats.functions, 2)
    }

    /// A module named again (FatPei, created as `LZMA-section`) carries its
    /// name in a publish whose artifact is the same as before.
    func testTheSameAnalysisPutUnderANewNameTakesTheName() throws {
        var identity = module()
        let data = artifact()
        _ = try store.putAnalysis(module: identity, recipe: recipe(), artifact: data)
        identity.name = "FatPei"
        let renamed = try store.putAnalysis(module: identity, recipe: recipe(), artifact: data)
        XCTAssertEqual(renamed.module.name, "FatPei")
        XCTAssertEqual(try store.analysis(module: identity.sha256, recipe: "code-v2-ghidra-12.1.2")?.module.name,
                       "FatPei")
    }

    func testRebindingTheSameAnalysisUpdatesOnlyWhatIsNamed() throws {
        let identity = module()
        let data = artifact()
        let first = try store.putAnalysis(
            module: identity, recipe: recipe(), artifact: data,
            source: SourceIdentity(document: "d1", node: "0.1"))
        XCTAssertEqual(first.source.node, "0.1")

        let rebound = try store.putAnalysis(
            module: identity, recipe: recipe(), artifact: data,
            source: SourceIdentity(document: "d1", node: "0.2"))
        XCTAssertEqual(rebound.source.node, "0.2")
        XCTAssertEqual(
            try store.analysis(module: identity.sha256, recipe: "code-v2-ghidra-12.1.2")?.source.node,
            "0.2")

        // A re-put that names no node keeps the one already written.
        let kept = try store.putAnalysis(module: identity, recipe: recipe(), artifact: data)
        XCTAssertEqual(kept.source.node, "0.2")
        XCTAssertEqual(kept.source.document, "d1")
    }

    func testARecipeNameCannotEscapeItsDirectory() {
        XCTAssertThrowsError(try store.putAnalysis(
            module: module(), recipe: recipe("../../outside"), artifact: artifact()))
    }

    func testTwoRecipesAreTwoAnalysesOfTheSameModule() throws {
        let identity = module()
        try store.putAnalysis(module: identity, recipe: recipe(), artifact: artifact(functions: 1))
        try store.putAnalysis(module: identity, recipe: recipe("code-v2-ghidra-12.2"),
                              artifact: artifact(functions: 2))
        XCTAssertEqual(store.recipes(ofModule: identity.sha256),
                       ["code-v2-ghidra-12.1.2", "code-v2-ghidra-12.2"])
    }

    // MARK: - References and collection

    func testAReferenceKeepsItsAnalysisAndGCLeavesTheRest() throws {
        let first = try store.putAnalysis(module: module("one"), recipe: recipe(),
                                          artifact: artifact(functions: 1))
        let second = try store.putAnalysis(module: module("two"), recipe: recipe(),
                                           artifact: artifact(functions: 2))
        try store.setRef("project", analyses: [first.key!])

        let report = try store.collectGarbage(dryRun: false, deleteUnreferencedAnalyses: true)
        XCTAssertEqual(report.analyses, 1)
        XCTAssertNotNil(try store.analysis(module: first.module.sha256))
        XCTAssertNil(try store.analysis(module: second.module.sha256))
        XCTAssertEqual(store.referencedKeys(), [first.key!])
    }

    func testGCAgainstAnEmptyReferenceSetKeepsAnalyses() throws {
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact())
        let report = try store.collectGarbage(dryRun: false, deleteUnreferencedAnalyses: false)
        XCTAssertEqual(report.analyses, 0)
        XCTAssertNotNil(try store.analysis(module: manifest.module.sha256))
    }

    func testAnObjectNoManifestNamesIsCollected() throws {
        let digest = try store.putObject(Data("orphan".utf8))
        let report = try store.collectGarbage(dryRun: false)
        XCTAssertEqual(report.objects, 1)
        XCTAssertFalse(store.hasObject(digest))
    }

    /// An unfinished publish's journal keeps the objects it names from a
    /// collection: the publish finishes with them.
    func testAJournalKeepsItsObjectsFromACollection() throws {
        let named = try store.putObject(Data("exported".utf8))
        let orphan = try store.putObject(Data("orphan".utf8))
        let journal = try JSONSerialization.data(withJSONObject: ["id": "j1", "objects": [named.hex]])
        try store.putJournal(id: "j1", data: journal)
        XCTAssertEqual(try store.journals().map(\.id), ["j1"])
        let report = try store.collectGarbage(dryRun: false)
        XCTAssertEqual(report.objects, 1)
        XCTAssertTrue(store.hasObject(named))
        XCTAssertFalse(store.hasObject(orphan))
        try store.deleteJournal(id: "j1")
        XCTAssertEqual(try store.journals().count, 0)
        XCTAssertEqual(try store.collectGarbage(dryRun: false).objects, 1, "with the journal gone, it goes")
        XCTAssertThrowsError(try store.putJournal(id: "../x", data: journal), "a journal's name stays in its folder")
    }

    /// A type archive's versions follow one another, are never rewritten, and
    /// a version put again with the same files — a journal finishing — is the same.
    func testTypeArchiveVersionsFollowOneAnotherAndAreNeverRewritten() throws {
        func files(_ archive: String) throws -> [String: SHA256Digest] {
            ["archive.gdt": try store.putObject(Data(archive.utf8)),
             "origin.json": try store.putObject(Data("{}".utf8)),
             "withdrawn.json": try store.putObject(Data("{}".utf8))]
        }
        XCTAssertNil(try store.typeArchive(bits: "Ia32"))
        let first = TypeArchiveVersion(version: 1, files: try files("one"), at: "2026-11-06T10:00:00Z", by: nil,
                                       module: nil, rev: nil)
        XCTAssertThrowsError(try store.putTypeArchive(bits: "Ia32", version: { var v = first; v.version = 2; return v }()),
                             "the first version is 1")
        try store.putTypeArchive(bits: "Ia32", version: first)
        try store.putTypeArchive(bits: "Ia32", version: first)
        XCTAssertEqual(try store.typeArchive(bits: "Ia32")?.versions.count, 1, "the same version again is the same")
        var other = first
        other.files = try files("another one")
        XCTAssertThrowsError(try store.putTypeArchive(bits: "Ia32", version: other), "a kept version is not rewritten")
        var skipped = other
        skipped.version = 3
        XCTAssertThrowsError(try store.putTypeArchive(bits: "Ia32", version: skipped), "versions do not skip")
        var second = other
        second.version = 2
        second.added = ["NEW_TYPE"]
        try store.putTypeArchive(bits: "Ia32", version: second)
        XCTAssertEqual(try store.typeArchive(bits: "Ia32")?.current?.version, 2)
        XCTAssertEqual(try Data(contentsOf: store.typeArchiveFolder(bits: "Ia32", version: 2)
                                    .appendingPathComponent("archive.gdt")), Data("another one".utf8))
        XCTAssertThrowsError(try store.typeArchive(bits: "../x"), "a group names one of the three")
        // An EC module's types (NDS32) are kept in their own archive.
        try store.putTypeArchive(bits: "Nds32", version: first)
        XCTAssertEqual(try store.typeArchive(bits: "Nds32")?.current?.version, 1)
        XCTAssertEqual(store.verify(), [])
        // Kept outside objects/: a collection takes the objects, the versions stay.
        try store.collectGarbage(dryRun: false)
        XCTAssertEqual(store.verify(), [])
        try Data("damaged".utf8).write(to: store.typeArchiveFolder(bits: "Ia32", version: 1)
                                            .appendingPathComponent("archive.gdt"))
        XCTAssertEqual(store.verify(), ["private/types/Ia32/1/archive.gdt: not the file index.json names"])
    }

    /// A mirror holds what was asked of it: a manifest naming an object it has
    /// not fetched yet is not a damaged store, and the same store with no source
    /// to fetch it from is.
    func testAVerifyOnAMirrorDoesNotCountWhatItHasNotFetched() throws {
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact())
        try FileManager.default.removeItem(at: directory.appendingPathComponent("objects/\(manifest.artifact.sha256.hex)"))
        XCTAssertFalse(store.verify().isEmpty, "with no source, an object gone is a problem")
        defer { ContentStore.register(partSource: nil, forRoot: directory) }
        ContentStore.register(partSource: .init(root: { _ in nil }, files: { _ in [:] }), forRoot: directory)
        XCTAssertEqual(try ContentStore(root: directory).verify(), [])
    }

    func testAVerifyIsQuietOnASoundStore() throws {
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact())
        try store.setRef("project", analyses: [manifest.key!])
        XCTAssertEqual(store.verify(), [])
    }

    // MARK: - Bundles

    func testABundleCarriesTheManifestAndTheArtifact() throws {
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(functions: 4))
        let bundle = directory.appendingPathComponent("bundle.zip")
        try store.exportBundle([manifest.key!], to: bundle)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.path))

        let other = try ContentStore(root: directory.appendingPathComponent("other", isDirectory: true))
        let imported = try other.importBundle(from: bundle)
        XCTAssertEqual(imported.imported.count, 1)
        XCTAssertEqual(try other.analysis(module: manifest.module.sha256)?.artifact,
                       manifest.artifact)
        XCTAssertEqual(other.verify(), [])
    }

    /// A bundle written by the Python store: the Swift reader has to read the
    /// same entries and the same snake_case manifest.
    func testAPythonBundleImports() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bundle", withExtension: "zip",
                                                  subdirectory: "Fixtures"))
        let imported = try store.importBundle(from: url).imported
        XCTAssertEqual(imported.count, 1)
        let manifest = try XCTUnwrap(imported.first)
        XCTAssertEqual(manifest.module.name, "Fixture")
        XCTAssertEqual(manifest.recipe.id, "code-v2-ghidra-12.1.2")
        XCTAssertEqual(manifest.stats.functions, 2)
        XCTAssertEqual(manifest.stats.instructions, 3)
        XCTAssertEqual(manifest.stats.strings, 1)
        XCTAssertEqual(manifest.stats.postCodeWrites, 1)
        XCTAssertEqual(manifest.stats.statusCodeCandidates, 1)
        XCTAssertEqual(store.verify(), [])
    }

    // MARK: - Readings

    private func reading(_ rev: Int, project: String = "p") -> AnalysisReading {
        AnalysisReading(project: project, rev: rev)
    }

    func testTheOrderOfTwoReadings() {
        XCTAssertEqual(ReadingOrder(incoming: nil, stored: nil), .unreviewed)
        XCTAssertEqual(ReadingOrder(incoming: reading(1), stored: nil), .newer)
        XCTAssertEqual(ReadingOrder(incoming: nil, stored: reading(1)), .unreviewedOverReviewed)
        XCTAssertEqual(ReadingOrder(incoming: reading(2), stored: reading(1)), .newer)
        XCTAssertEqual(ReadingOrder(incoming: reading(1), stored: reading(1)), .notNewer)
        XCTAssertEqual(ReadingOrder(incoming: reading(1), stored: reading(2)), .notNewer)
        // One history: a project an older build named a reading by is no other.
        XCTAssertEqual(ReadingOrder(incoming: reading(9, project: "q"), stored: reading(1)), .newer)
        XCTAssertEqual(ReadingOrder(incoming: reading(1, project: "q"), stored: reading(9)), .notNewer)
    }

    func testALaterPublishReplacesTheReadingAndAnEarlierOneIsRefused() throws {
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(functions: 1),
                              reading: reading(1))
        let second = try store.putAnalysis(module: module(), recipe: recipe(),
                                           artifact: artifact(functions: 2), reading: reading(2))
        XCTAssertEqual(try store.analysis(module: module().sha256)?.artifact, second.artifact)
        XCTAssertThrowsError(try store.putAnalysis(module: module(), recipe: recipe(),
                                                   artifact: artifact(functions: 3), reading: reading(2)))
    }

    func testAMechanicalRunDoesNotReplaceAReadingUnlessTold() throws {
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(functions: 1),
                              reading: reading(1))
        XCTAssertThrowsError(try store.putAnalysis(module: module(), recipe: recipe(),
                                                   artifact: artifact(functions: 2), replace: true))
        let replaced = try store.putAnalysis(module: module(), recipe: recipe(),
                                             artifact: artifact(functions: 2), discardReading: true)
        XCTAssertNil(replaced.reading)
    }

    func testAReadingReplacesAMechanicalArtifact() throws {
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(functions: 1))
        let read = try store.putAnalysis(module: module(), recipe: recipe(),
                                         artifact: artifact(functions: 2), reading: reading(1))
        XCTAssertEqual(try store.analysis(module: module().sha256)?.reading, read.reading)
    }

    /// A comment changes the review document and not the artifact: the same
    /// artifact takes a newer reading, and nothing else. A module has one
    /// history: a reading an older build named by another project is only a
    /// revision of it.
    func testTheSameArtifactTakesANewerReadingOnly() throws {
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact())
        let adopted = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                            reading: reading(1))
        XCTAssertEqual(adopted.reading, reading(1))
        let newer = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                          reading: reading(5))
        XCTAssertEqual(newer.reading, reading(5))
        let older = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                          reading: reading(2))
        XCTAssertEqual(older.reading, reading(5))
        let other = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                          reading: reading(3, project: "q"))
        XCTAssertEqual(other.reading, reading(5))
        let later = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                          reading: reading(9, project: "q"))
        XCTAssertEqual(later.reading, reading(9, project: "q"))
    }

    /// A later revision that printed the artifact a recipe already holds is the
    /// module's newest, though another recipe was written since that artifact was.
    func testARevisionOfTheSameArtifactIsTheNewestOverAnotherRecipe() throws {
        let first = recipe("code-v2-ghidra-12.1.2"), second = recipe("code-v2-ghidra-12.2")
        try store.putAnalysis(module: module(), recipe: first, artifact: artifact(), reading: reading(1))
        Thread.sleep(forTimeInterval: 1.1)
        try store.putAnalysis(module: module(), recipe: second, artifact: artifact(), reading: reading(2))
        XCTAssertEqual(try store.analysis(module: module().sha256)?.recipe.id, second.id)
        Thread.sleep(forTimeInterval: 1.1)
        try store.putAnalysis(module: module(), recipe: first, artifact: artifact(), reading: reading(3))
        let newest = try store.analysis(module: module().sha256)
        XCTAssertEqual(newest?.recipe.id, first.id)
        XCTAssertEqual(newest?.reading, reading(3))
    }

    /// The table of `Design/GHIDRA_SHARED_PLAN.md` §5.6, at bundle import.
    func testABundleImportTakesEachAnalysisByItsReading() throws {
        let other = try ContentStore(root: directory.appendingPathComponent("other", isDirectory: true))
        func bundle(_ reading: AnalysisReading?, functions: Int, module label: String) throws -> URL {
            let source = try ContentStore(root: directory.appendingPathComponent(UUID().uuidString))
            let manifest = try source.putAnalysis(module: module(label), recipe: recipe(),
                                                  artifact: artifact(functions: functions),
                                                  reading: reading)
            let url = directory.appendingPathComponent("\(UUID().uuidString).zip")
            try source.exportBundle([manifest.key!], to: url)
            return url
        }
        // An older revision is skipped, a newer one replaces.
        try other.putAnalysis(module: module("a"), recipe: recipe(), artifact: artifact(functions: 2),
                              reading: reading(2))
        XCTAssertEqual(try other.importBundle(from: bundle(reading(1), functions: 1, module: "a")).skipped.count, 1)
        XCTAssertEqual(try other.importBundle(from: bundle(reading(3), functions: 3, module: "a")).imported.count, 1)
        XCTAssertEqual(try other.analysis(module: module("a").sha256)?.reading?.rev, 3)
        // A mechanical artifact never replaces a reading.
        XCTAssertEqual(try other.importBundle(from: bundle(nil, functions: 4, module: "a")).skipped.count, 1)
        // One history: a reading an older build named by another project is
        // compared by its revision alone, and nothing is kept aside.
        let named = try other.importBundle(from: bundle(reading(1, project: "q"), functions: 5, module: "a"))
        XCTAssertEqual(named.skipped.count, 1)
        XCTAssertEqual(named.conflicts.count, 0)
        XCTAssertEqual(other.conflicts().count, 0)
        XCTAssertEqual(try other.analysis(module: module("a").sha256)?.reading?.rev, 3)
        XCTAssertEqual(other.verify(), [])
    }

    func testGCKeepsTheReviewDocumentAReadingNames() throws {
        let document = try store.putObject(Data(#"{"schema":1}"#.utf8))
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                              reading: AnalysisReading(project: "p", rev: 1, review: document))
        XCTAssertEqual(try store.collectGarbage(dryRun: false).objects, 0)
        XCTAssertTrue(store.hasObject(document))
        XCTAssertEqual(store.verify(), [])
        try FileManager.default.removeItem(at: store.objectURL(document))
        XCTAssertEqual(store.verify().count, 1)
    }

    // MARK: - Review history

    /// The commit order of `Design/GHIDRA_SHARED_PLAN.md` §5.4: document,
    /// history entry, analysis.
    private func publish(_ rev: Int, document text: String, project: String = "p",
                         functions: Int = 1) throws -> AnalysisReading {
        let document = try store.putObject(Data(text.utf8))
        let reading = AnalysisReading(project: project, rev: rev, review: document)
        try store.recordRevision(module: module().sha256, reading: reading, by: "agent")
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(functions: functions),
                              reading: reading)
        return reading
    }

    func testTheHistoryKeepsEveryRevisionAndGCKeepsTheirDocuments() throws {
        let first = try publish(1, document: #"{"rev":1}"#)
        let second = try publish(2, document: #"{"rev":2}"#, functions: 2)
        let history = try XCTUnwrap(try store.reviewHistory(module: module().sha256))
        XCTAssertEqual(history.revisions.map(\.rev), [1, 2])
        XCTAssertEqual(history.revisions.map(\.by), ["agent", "agent"])
        XCTAssertEqual(try store.collectGarbage(dryRun: false).objects, 1, "only the first artifact goes")
        XCTAssertTrue(store.hasObject(first.review!), "an earlier revision's document is the base for a diff")
        XCTAssertTrue(store.hasObject(second.review!))
        XCTAssertEqual(store.verify(), [])
    }

    /// The module's kept project lives in the store's private part, beside the
    /// revision it belongs to: one per module, the newest replacing the one
    /// before. `verify` checks its sum and its revision; `gc` leaves it; it is
    /// no object, so nothing serves or mirrors it by a digest.
    func testAProjectIsKeptPrivatelyAtItsRevision() throws {
        let document = try store.putObject(Data(#"{"rev":1}"#.utf8))
        let code = try store.putObject(artifact())
        let reading = AnalysisReading(project: "p", rev: 1, review: document)
        try store.recordRevision(module: module().sha256, reading: reading, artifact: code, by: "agent")
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(), reading: reading)
        let environment = ProjectEnvironment(ghidra: "12.2", languagePatch: "descriptor-tables-1", types: "t",
                                             passes: ["ApplyUefi.java"], recipe: recipe().id, ownerBuild: 7)
        let file = directory.appendingPathComponent("made.zip")
        try Data("first project".utf8).write(to: file)
        XCTAssertNil(try store.project(module: module().sha256))
        let record = try store.putProject(module: module().sha256, file: file, rev: 1, artifact: code,
                                          review: document, environment: environment)
        XCTAssertEqual(try store.project(module: module().sha256), record)
        XCTAssertEqual(try Data(contentsOf: store.projectFile(module().sha256)), Data("first project".utf8))
        XCTAssertEqual(store.projects(), [module().sha256])
        XCTAssertFalse(store.hasObject(record.sha256), "the project is no object")
        XCTAssertEqual(store.verify(), [])
        XCTAssertEqual(try store.collectGarbage(dryRun: false).objects, 0)
        XCTAssertNotNil(try store.project(module: module().sha256), "gc leaves the private part")

        // The newest replaces the one before.
        try Data("second project".utf8).write(to: file)
        try store.putProject(module: module().sha256, file: file, rev: 1, artifact: code, review: document,
                             environment: environment)
        XCTAssertEqual(try Data(contentsOf: store.projectFile(module().sha256)), Data("second project".utf8))
        XCTAssertEqual(store.verify(), [])

        // A file that is not the record's, or a revision the history lacks, is a problem.
        try Data("changed behind the record".utf8).write(to: store.projectFile(module().sha256))
        XCTAssertEqual(store.verify().filter { $0.contains("project.zip is not") }.count, 1, "\(store.verify())")
        try store.putProject(module: module().sha256, file: file, rev: 9, artifact: code, review: document,
                             environment: environment)
        XCTAssertEqual(store.verify().filter { $0.contains("is not in the module's history") }.count, 1)
    }

    func testALanguagePatchBelongsToItsProcessor() {
        let line = "x86:descriptor-tables-1+NDS32:nds32-standby-1"
        XCTAssertEqual(LanguagePatches.for("x86", in: line), "descriptor-tables-1")
        XCTAssertEqual(LanguagePatches.for("NDS32", in: line), "nds32-standby-1")
        XCTAssertNil(LanguagePatches.for("ARM", in: line))
        XCTAssertNil(LanguagePatches.for("x86", in: nil))
        // A marker or a record without processors: by the name.
        XCTAssertEqual(LanguagePatches.for("x86", in: "descriptor-tables-1"), "descriptor-tables-1")
        XCTAssertNil(LanguagePatches.for("NDS32", in: "descriptor-tables-1"))
        XCTAssertEqual(LanguagePatches.for("NDS32", in: "nds32-standby-1"), "nds32-standby-1")
        // Two patches of one processor, from the marker and from an EC record.
        let both = "x86:descriptor-tables-1+NDS32:nds32-standby-1+NDS32:nds32-bmski33-1"
        XCTAssertEqual(LanguagePatches.for("NDS32", in: both), "nds32-standby-1+nds32-bmski33-1")
        XCTAssertEqual(LanguagePatches.for("x86", in: both), "descriptor-tables-1")
        XCTAssertEqual(LanguagePatches.for("NDS32", in: "nds32-standby-1+nds32-bmski33-1"),
                       "nds32-standby-1+nds32-bmski33-1")
        XCTAssertNil(LanguagePatches.for("x86", in: "nds32-standby-1+nds32-bmski33-1"))
    }

    func testAnEnvironmentSaysWhatAnInstallDoesNotShare() {
        let made = ProjectEnvironment(ghidra: "12.2", languagePatch: "descriptor-tables-1", types: nil, passes: [],
                                      recipe: "r", ownerBuild: 1)
        XCTAssertEqual(made.differences(ghidra: "12.2", languagePatch: "descriptor-tables-1"), [])
        XCTAssertEqual(made.differences(ghidra: "12.3", languagePatch: nil).count, 2)
        // A patch added to the install (nds32-standby-1) opens it; one taken away does not.
        XCTAssertEqual(made.differences(ghidra: "12.2", languagePatch: "descriptor-tables-1+nds32-standby-1"), [])
        let both = ProjectEnvironment(ghidra: "12.2", languagePatch: "descriptor-tables-1+nds32-standby-1", types: nil,
                                      passes: [], recipe: "r", ownerBuild: 1)
        XCTAssertEqual(both.differences(ghidra: "12.2", languagePatch: "descriptor-tables-1").count, 1)
    }

    /// A revision keeps the code it published: the history names the
    /// artifact, `gc` keeps it although no analysis manifest does, `verify`
    /// says when it is gone, and a revision naming one the store does not
    /// hold is refused.
    func testARevisionKeepsTheCodeItPublished() throws {
        let document = try store.putObject(Data(#"{"rev":1}"#.utf8))
        let code = SHA256Digest(data: artifact())
        try store.putObject(artifact())
        let reading = AnalysisReading(project: "p", rev: 1, review: document)
        try store.recordRevision(module: module().sha256, reading: reading, artifact: code, by: "agent")
        // The analysis names other bytes: the revision's code is kept by the
        // history alone, which is the point.
        try store.putAnalysis(module: module(), recipe: recipe(),
                              artifact: Data("the analysis's own artifact".utf8), reading: reading)
        XCTAssertEqual(try store.reviewHistory(module: module().sha256)?.revisions.last?.artifact, code)
        XCTAssertEqual(try store.collectGarbage(dryRun: false).objects, 0, "the history keeps the code")
        XCTAssertTrue(store.hasObject(code))
        XCTAssertEqual(store.verify(), [])
        XCTAssertEqual(try store.object(code), artifact())

        try FileManager.default.removeItem(at: store.objectURL(code))
        XCTAssertEqual(store.verify().count, 1)
        XCTAssertTrue(store.verify()[0].contains("artifact"), store.verify()[0])
        XCTAssertThrowsError(try store.recordRevision(
            module: module().sha256, reading: AnalysisReading(project: "p", rev: 2, review: document),
            artifact: SHA256Digest(data: Data("never stored".utf8))))
    }

    func testARevisionNeedsItsDocumentFirst() {
        let missing = SHA256Digest(data: Data("not stored".utf8))
        XCTAssertThrowsError(try store.recordRevision(
            module: module().sha256, reading: AnalysisReading(project: "p", rev: 1, review: missing)))
        XCTAssertThrowsError(try store.recordRevision(
            module: module().sha256, reading: AnalysisReading(project: "p", rev: 1)))
    }

    func testAPublishThatStoppedAfterTheHistoryIsReportedAndRepeatedOver() throws {
        _ = try publish(1, document: #"{"rev":1}"#)
        // Revision 2 recorded, its analysis never stored.
        let stray = try store.putObject(Data(#"{"rev":"2, first try"}"#.utf8))
        try store.recordRevision(module: module().sha256,
                                 reading: AnalysisReading(project: "p", rev: 2, review: stray))
        XCTAssertEqual(store.verify().count, 1)
        XCTAssertTrue(store.verify()[0].contains("revision 2 is ahead of its analysis"), store.verify()[0])
        // The next publish is revision 2 again, and overwrites the entry.
        let again = try publish(2, document: #"{"rev":2}"#, functions: 2)
        let history = try XCTUnwrap(try store.reviewHistory(module: module().sha256))
        XCTAssertEqual(history.revisions.map(\.rev), [1, 2])
        XCTAssertEqual(history.revisions.last?.review, again.review)
        XCTAssertEqual(store.verify(), [])
    }

    func testABundleCarriesTheReviewDocumentItsReadingNames() throws {
        let reading = try publish(1, document: #"{"functions":{}}"#)
        let url = directory.appendingPathComponent("reviewed.zip")
        try store.exportBundle([AnalysisKey(module: module().sha256, recipe: recipe().id)!], to: url)
        let other = try ContentStore(root: directory.appendingPathComponent("other", isDirectory: true))
        XCTAssertEqual(try other.importBundle(from: url).imported.count, 1)
        XCTAssertEqual(try other.object(reading.review!), Data(#"{"functions":{}}"#.utf8))
        XCTAssertEqual(other.verify(), [])
    }

    // MARK: - The module description

    /// A revision with a description: the description is an object of its
    /// own, recorded in the history, read back by the manifest, kept by gc,
    /// carried by a bundle, and missing is a problem `verify` names.
    func testTheDescriptionIsAnObjectTheReadingAndTheHistoryName() throws {
        let document = try store.putObject(Data(#"{"rev":1}"#.utf8))
        let description = try store.putObject(Data("# CpuPei\n\nInitialises the CPU.\n".utf8))
        let reading = AnalysisReading(project: "p", rev: 1, review: document, description: description)
        try store.recordRevision(module: module().sha256, reading: reading, by: "agent")
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                             reading: reading)
        XCTAssertEqual(try store.moduleDescription(for: manifest), "# CpuPei\n\nInitialises the CPU.\n")
        XCTAssertEqual(try store.reviewHistory(module: module().sha256)?.revisions.last?.description, description)
        XCTAssertEqual(try store.collectGarbage(dryRun: false).objects, 0)
        XCTAssertTrue(store.hasObject(description))

        let url = directory.appendingPathComponent("described.zip")
        try store.exportBundle([manifest.key!], to: url)
        let other = try ContentStore(root: directory.appendingPathComponent("other", isDirectory: true))
        XCTAssertEqual(try other.importBundle(from: url).imported.count, 1)
        XCTAssertEqual(try other.object(description), Data("# CpuPei\n\nInitialises the CPU.\n".utf8))

        try FileManager.default.removeItem(at: store.objectURL(description))
        XCTAssertEqual(store.verify().count, 2, "the manifest and the history both name it")
    }

    /// Only the description changed: the same artifact takes the next
    /// revision, and the history records it.
    func testADescriptionAloneMakesTheNextRevision() throws {
        let document = try store.putObject(Data(#"{"rev":1}"#.utf8))
        let first = AnalysisReading(project: "p", rev: 1, review: document)
        try store.recordRevision(module: module().sha256, reading: first)
        try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(), reading: first)
        let description = try store.putObject(Data("# Module\n".utf8))
        let second = AnalysisReading(project: "p", rev: 2, review: document, description: description)
        try store.recordRevision(module: module().sha256, reading: second)
        let manifest = try store.putAnalysis(module: module(), recipe: recipe(), artifact: artifact(),
                                             reading: second)
        XCTAssertEqual(manifest.reading, second)
        XCTAssertEqual(try store.reviewHistory(module: module().sha256)?.revisions.map(\.rev), [1, 2])
        var undescribed = manifest
        undescribed.reading = first
        XCTAssertNil(try store.moduleDescription(for: undescribed))
    }

    func testARevisionNeedsItsDescriptionFirst() throws {
        let document = try store.putObject(Data(#"{"rev":1}"#.utf8))
        let missing = SHA256Digest(data: Data("# not stored\n".utf8))
        XCTAssertThrowsError(try store.recordRevision(
            module: module().sha256,
            reading: AnalysisReading(project: "p", rev: 1, review: document, description: missing)))
    }

    func testOneBadEntryDoesNotStopTheRestOfABundle() throws {
        let first = try store.putAnalysis(module: module("a"), recipe: recipe(), artifact: artifact(functions: 1))
        let second = try store.putAnalysis(module: module("b"), recipe: recipe(), artifact: artifact(functions: 2))
        let url = directory.appendingPathComponent("two.zip")
        try store.exportBundle([first.key!, second.key!], to: url)
        let other = try ContentStore(root: directory.appendingPathComponent("other", isDirectory: true))
        try other.putAnalysis(module: module("a"), recipe: recipe(), artifact: artifact(functions: 9))
        let result = try other.importBundle(from: url)
        XCTAssertEqual(result.skipped.map(\.key), [first.key!.description])
        XCTAssertEqual(result.imported.map(\.key), [second.key])
        // The skipped artifact's object is stored all the same.
        XCTAssertTrue(other.hasObject(first.artifact.sha256))
    }

    func testTheUEFIRecipeAndPhaseSurviveARebind() throws {
        var uefi = recipe()
        uefi.types = "edk2-stable202608"
        uefi.passes = ["ApplyUefi.java"]
        var identity = module()
        identity.phase = "pei"
        try store.putAnalysis(module: identity, recipe: uefi, artifact: artifact())
        let rebound = try store.putAnalysis(module: identity, recipe: uefi, artifact: artifact(),
                                            source: SourceIdentity(node: "0.1"))
        XCTAssertEqual(rebound.recipe.types, "edk2-stable202608")
        XCTAssertEqual(rebound.recipe.passes, ["ApplyUefi.java"])
        XCTAssertEqual(try store.analysis(module: identity.sha256)?.module.phase, "pei")
    }

    func testTheTimestampMatchesThePythonStoresShape() {
        XCTAssertTrue(Timestamps.now().hasSuffix("+00:00"))
    }

    // MARK: - What a revision changed

    private func codeArtifact(_ functions: [(String, String?)]) -> Data {
        let list = functions.map { entry, c -> [String: Any] in
            var function: [String: Any] = ["entry": entry, "name": entry, "instructions": []]
            if let c { function["c"] = c }
            return function
        }
        return try! JSONSerialization.data(withJSONObject: ["script_version": 5, "functions": list], options: .sortedKeys)
    }

    func testARevisionRecordsTheFunctionsItChanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Changed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root)
        let module = SHA256Digest(data: Data("module".utf8))
        let review = try store.putObject(Data("review".utf8))
        // As a publish does: the revision the store numbers, then its analysis.
        func record(_ rev: Int, _ functions: [(String, String?)], review: SHA256Digest = review) throws -> ReviewRevision {
            let code = codeArtifact(functions)
            let artifact = try store.putObject(code)
            let history = try store.recordRevision(module: module, reading: AnalysisReading(rev: 0, review: review),
                                                   artifact: artifact)
            let recorded = try XCTUnwrap(history.revisions.last)
            XCTAssertEqual(recorded.rev, rev, "the store numbers the revisions")
            try store.putAnalysis(module: ModuleIdentity(sha256: module, size: 1, name: "M", kind: "PE32",
                                                         language: "x86:LE:32:default", imageBase: "0x0"),
                                  recipe: AnalysisRecipe(id: "r", exporter: 10, ghidra: "12.2", script: "ExportCode.java",
                                                         types: nil, passes: nil),
                                  artifact: code, reading: AnalysisReading(rev: recorded.rev, review: review))
            return recorded
        }
        let first = try record(1, [("0x10", "int a;\n"), ("0x20", "int b;\n"), ("0x30", nil)])
        XCTAssertEqual(first.changedFunctions, ["0x10", "0x20"], "all there is, at the start")
        let second = try record(2, [("0x10", "int a;\n"), ("0x20", "int c;\n"), ("0x30", nil)])
        XCTAssertEqual(second.changedFunctions, ["0x20"])
        XCTAssertEqual(second.changedEntries, [CodeAddress(0x20)])
        let third = try record(3, [("0x20", "int c;\n"), ("0x30", "new\n")])
        XCTAssertEqual(third.changedFunctions, ["0x10", "0x30"], "one gone and one that gained C")
        let unchanged = try record(3, [("0x20", "int c;\n"), ("0x30", "new\n")])
        XCTAssertEqual(unchanged, third, "what the last revision holds is that revision")
        let same = try record(4, [("0x20", "int c;\n"), ("0x30", "new\n")], review: try store.putObject(Data("other".utf8)))
        XCTAssertEqual(same.changedFunctions, [], "the same code changes nothing")
    }

    /// A history from before says nothing; the store works it out once, and a
    /// mirror, whose code may not be here, leaves it to its server.
    func testAnOlderHistoryIsWorkedOutOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Backfill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root)
        let module = SHA256Digest(data: Data("module".utf8))
        let review = try store.putObject(Data("review".utf8))
        let one = try store.putObject(codeArtifact([("0x10", "a\n")]))
        let two = try store.putObject(codeArtifact([("0x10", "b\n")]))
        let old = ReviewHistory(module: module, revisions: [
            ReviewRevision(project: "p", rev: 1, review: review, artifact: one, recordedAt: "t"),
            ReviewRevision(project: "p", rev: 2, review: review, artifact: two, recordedAt: "t"),
            ReviewRevision(project: "p", rev: 3, review: review, recordedAt: "t")
        ])
        let url = store.reviewHistoryURL(module)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        text = text.replacingOccurrences(of: "\"changed_functions\":null,", with: "")
        try Data(text.utf8).write(to: url)
        XCTAssertNil(try store.reviewHistory(module: module)?.revisions[0].changedFunctions, "an older history reads")

        var mirror = store
        mirror.objectSource = { _ in Data() }
        XCTAssertFalse(try mirror.backfillChangedFunctions(module: module))

        XCTAssertEqual(store.backfillChangedFunctions(), 1)
        let revisions = try XCTUnwrap(store.reviewHistory(module: module)?.revisions)
        XCTAssertEqual(revisions[0].changedFunctions, ["0x10"])
        XCTAssertEqual(revisions[1].changedFunctions, ["0x10"])
        XCTAssertNil(revisions[2].changedFunctions, "no code, nothing to say")
        XCTAssertEqual(store.backfillChangedFunctions(), 0, "once")
    }

    /// Only a mirror lacking the object has anything to fetch.
    func testAStoreMustFetchOnlyWhatAMirrorLacks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var store = try ContentStore(root: root)
        let held = try store.putObject(Data("held".utf8))
        let absent = SHA256Digest(data: Data("absent".utf8))
        XCTAssertFalse(store.mustFetch(absent), "a store of its own has nowhere to fetch from")
        store.objectSource = { _ in Data() }
        XCTAssertTrue(store.mustFetch(absent))
        XCTAssertFalse(store.mustFetch(held))
    }

    func testAMirrorMustFetchOnlyThePartsOfWhatIsRead() throws {
        func function(_ entry: Int) -> [String: Any] {
            let name = "F\(entry)", address = "0x\(String(entry, radix: 16))"
            return ["entry": address, "name": name, "signature": "void \(name)(void)", "size": 1,
                    "c": "void \(name)(void) { /* \(String(repeating: name, count: 40)) */ }",
                    "instructions": [["address": address, "bytes": "C3", "mnemonic": "RET", "text": "RET"]]]
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try ContentStore(root: folder.appendingPathComponent("server"))
        let artifact = try JSONSerialization.data(withJSONObject: [
            "script_version": 9, "program": ["image_base": "0x0"],
            "functions": [function(0x1000), function(0x2000)]
        ], options: [.sortedKeys])
        let digest = try server.putObject(artifact)
        let parts = server.parts(of: digest)
        XCTAssertEqual(try server.objectRoot(digest).flatMap { PartedObject.functions(ofRoot: $0) }?.count, 2,
                       "the artifact is cut, or this tests nothing")

        var mirror = try ContentStore(root: folder.appendingPathComponent("mirror"))
        mirror.partSource = ContentStore.PartSource(root: { try server.objectRoot($0) },
                                                    files: { names in
            try Dictionary(uniqueKeysWithValues: names.map { ($0, try server.gzippedObject($0)) })
        })
        let first = try XCTUnwrap(CodeAddress(hex: "0x1000"))
        XCTAssertTrue(mirror.mustFetch(digest, function: first), "the root is not here")
        try mirror.fetch(digest, function: first)
        XCTAssertFalse(mirror.mustFetch(digest, function: first), "all that function takes is here")
        XCTAssertTrue(mirror.mustFetch(digest, function: CodeAddress(hex: "0x2000")), "the other's part is not")
        XCTAssertTrue(mirror.mustFetch(digest), "nor is the whole here")
        XCTAssertLessThan(parts.filter(mirror.hasObject).count, parts.count)
        try mirror.fetch(digest)
        XCTAssertFalse(mirror.mustFetch(digest))
    }

    // MARK: - Earlier projects

    /// What an earlier project of a module left — its analyses, its revisions —
    /// goes, and the newest stays; a registry entry whose source is one of those
    /// revisions stops it until it is decided.
    func testAnEarlierProjectsAnalysesAndRevisionsGoAndTheNewestStays() throws {
        let identity = module()
        let review = try store.putObject(Data("review".utf8))
        // An earlier project's three revisions, then the project that replaced it starts at 1.
        try store.putAnalysis(module: identity, recipe: recipe("r-a-old"), artifact: artifact(functions: 1),
                              reading: AnalysisReading(project: "old", rev: 3, review: review))
        try store.putAnalysis(module: identity, recipe: recipe("r-b-new"), artifact: artifact(functions: 2),
                              reading: AnalysisReading(project: "new", rev: 1, review: review))
        let rows = [("old", 1, 1), ("old", 2, 2), ("old", 3, 3), ("new", 1, 5)].map {
            ReviewRevision(project: $0.0, rev: $0.1, review: review, recordedAt: "2026-10-0\($0.2)T00:00:00Z")
        }
        try store.atomicWrite(try store.encoder.encode(ReviewHistory(module: identity.sha256, revisions: rows)),
                              to: store.reviewHistoryURL(identity.sha256))

        // An entry whose source is the earlier project's revision 2, taken when it was recorded.
        var index = LibraryIndex()
        let body = LibraryBody(size: 0x40, full: "aa", specific: "bb")
        let object = try store.putObject(Data("entry".utf8))
        let earlier = LibrarySource(module: identity.sha256, address: "0x10", rev: 2, by: nil)
        index.entries[body.key] = LibraryIndexEntry(
            version: 1, entry: object, name: "Helper", kind: "library.edk2", source: earlier,
            variants: [LibraryVariant(body: body, module: identity.sha256)])
        var history = LibraryHistory(id: body.key, versions: [
            LibraryVersion(version: 1, entry: object, source: earlier, reason: nil, recordedAt: "2026-10-02T00:00:10Z")])
        try store.atomicWrite(try store.encoder.encode(index), to: store.libraryIndexURL)
        try store.atomicWrite(try store.encoder.encode(history), to: store.libraryHistoryURL(body.key))

        let plan = try store.dropEarlierProjects(apply: false)
        XCTAssertEqual(plan.modules.map(\.current), ["new"])
        XCTAssertEqual(plan.modules.first?.analyses, ["r-a-old"])
        XCTAssertEqual(plan.modules.first?.revisions.map(\.rev), [1, 2, 3])
        XCTAssertEqual(plan.modules.first?.keptRecipe, "r-b-new")
        XCTAssertEqual(plan.sources.map(\.name), ["Helper"])
        XCTAssertFalse(plan.applied)
        XCTAssertEqual(store.recipes(ofModule: identity.sha256).sorted(), ["r-a-old", "r-b-new"],
                       "a plan removes nothing")
        XCTAssertThrowsError(try store.dropEarlierProjects(apply: true), "an entry's source is on the list")
        XCTAssertEqual(store.recipes(ofModule: identity.sha256).count, 2, "a refusal removes nothing")

        // The entry's next version comes from the revision that stays — the new
        // project's revision 1, not the earlier one's of the same number: the
        // time tells them apart. Now the drop goes through; the old row is counted.
        let kept = LibrarySource(module: identity.sha256, address: "0x10", rev: 1, by: nil)
        index.entries[body.key]?.version = 2
        index.entries[body.key]?.source = kept
        history.versions.append(LibraryVersion(version: 2, entry: object, source: kept, reason: nil,
                                               recordedAt: "2026-10-05T00:00:10Z"))
        try store.atomicWrite(try store.encoder.encode(index), to: store.libraryIndexURL)
        try store.atomicWrite(try store.encoder.encode(history), to: store.libraryHistoryURL(body.key))
        XCTAssertEqual(try store.earlierProjects().sources, [])
        XCTAssertEqual(try store.earlierProjects().historyRows, 1)
        let rowsBefore = try XCTUnwrap(try store.reviewHistory(module: identity.sha256)).revisions
        XCTAssertEqual(rowsBefore.count, 4)
        let done = try store.dropEarlierProjects(apply: true)
        XCTAssertTrue(done.applied)
        XCTAssertEqual(done.analyses, 1)
        XCTAssertEqual(done.revisions, 3)
        XCTAssertEqual(store.recipes(ofModule: identity.sha256), ["r-b-new"])
        let left = try XCTUnwrap(try store.reviewHistory(module: identity.sha256)).revisions
        XCTAssertEqual(left.map(\.rev), [1])
        XCTAssertEqual(left.map(\.project), ["new"])
        // The history row the plan counted names a revision that is gone: verify says so.
        let problems = store.verify()
        XCTAssertEqual(problems.count, done.historyRows, "\(problems)")
        XCTAssertTrue(problems.first?.contains("version 1: its source names revision 2") ?? false, "\(problems)")
        XCTAssertEqual(try store.dropEarlierProjects(apply: false).modules, [], "nothing is left to drop")
    }

    /// A registry source that names a revision the module never got is a
    /// problem `verify` reports, and renumbering puts it on the one it is.
    func testASourceNamingNoRevisionIsReportedAndRenumbered() throws {
        let identity = module()
        let review = try store.putObject(Data("review".utf8))
        let history = ReviewHistory(module: identity.sha256, revisions: [1, 2].map {
            ReviewRevision(rev: $0, review: review, recordedAt: "2026-11-0\($0)T00:00:00Z")
        })
        try store.atomicWrite(try store.encoder.encode(history), to: store.reviewHistoryURL(identity.sha256))
        try store.putAnalysis(module: identity, recipe: recipe(), artifact: artifact(),
                              reading: AnalysisReading(rev: 2, review: review))
        let body = LibraryBody(size: 0x40, full: "aa", specific: "bb")
        let object = try store.putObject(Data("entry".utf8))
        let planned = LibrarySource(module: identity.sha256, address: "0x10", rev: 3, by: "agent")
        let earlier = LibrarySource(module: identity.sha256, address: "0x10", rev: 1, by: "agent")
        var index = LibraryIndex()
        index.entries[body.key] = LibraryIndexEntry(version: 2, entry: object, name: "Helper", kind: "library.amd",
                                                    source: planned,
                                                    variants: [LibraryVariant(body: body, module: identity.sha256)])
        let rows = LibraryHistory(id: body.key, versions: [
            LibraryVersion(version: 1, entry: object, source: earlier, reason: nil, recordedAt: "2026-11-01T00:00:01Z"),
            LibraryVersion(version: 2, entry: object, source: planned, reason: "taken", recordedAt: "2026-11-02T00:00:01Z")])
        try store.atomicWrite(try store.encoder.encode(index), to: store.libraryIndexURL)
        try store.atomicWrite(try store.encoder.encode(rows), to: store.libraryHistoryURL(body.key))

        let problems = store.verify()
        XCTAssertEqual(problems.count, 2, "\(problems)")
        XCTAssertTrue(problems.allSatisfy { $0.contains("names revision 3") }, "\(problems)")

        XCTAssertEqual(try store.renumberLibrarySources(module: identity.sha256, from: 3, to: 2, dryRun: true), 2)
        XCTAssertEqual(store.verify().count, 2, "a dry run writes nothing")
        XCTAssertEqual(try store.renumberLibrarySources(module: identity.sha256, from: 3, to: 2), 2)
        XCTAssertEqual(store.verify(), [])
        XCTAssertEqual(try store.libraryIndex().entries[body.key]?.source.rev, 2)
        XCTAssertEqual(try store.libraryHistory(id: body.key)?.versions.map(\.source.rev), [1, 2],
                       "only the rows that named the missing revision move")
        XCTAssertEqual(try store.renumberLibrarySources(module: identity.sha256, from: 3, to: 2), 0)
    }
}

