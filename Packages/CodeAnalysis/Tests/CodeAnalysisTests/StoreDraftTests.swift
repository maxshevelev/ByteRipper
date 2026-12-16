import XCTest
@testable import CodeAnalysis

/// A store's draft: what runs on it answers as after writing, the folder stays
/// as it is, and what it holds goes in whole or is finished.
final class StoreDraftTests: XCTestCase {
    private var folder: URL!
    private var store: ContentStore!
    private let module = SHA256Digest(data: Data("module".utf8))

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("StoreDraftTests-\(UUID().uuidString)")
        store = try ContentStore(root: folder)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private struct Stopped: Error {}

    private func journal(_ files: [StagedFile]) throws -> Data {
        struct Journal: Encodable { var files: [StagedFile] }
        return try JSONEncoder().encode(Journal(files: files))
    }

    private var tree: [String: Data] {
        var found: [String: Data] = [:]
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            if let data = try? Data(contentsOf: url) { found[String(url.path.dropFirst(folder.path.count))] = data }
        }
        return found
    }

    private func body(_ seed: UInt64, size: Int = 12) -> LibraryBody {
        LibraryBody(size: size, full: String(format: "%016llx", seed), specific: String(format: "%016llx", seed))
    }

    /// A revision, its analysis and an entry of the registry.
    @discardableResult
    private func write(to store: ContentStore, _ text: String, body seed: UInt64) throws -> AnalysisManifest {
        let review = try store.putObject(Data("{\"review\":\"\(text)\"}".utf8))
        let artifact = Data("{\"functions\":[],\"text\":\"\(text)\"}".utf8)
        let history = try store.recordRevision(module: module, reading: AnalysisReading(rev: 0, review: review),
                                               artifact: try store.putObject(artifact), by: "agent")
        _ = try store.putLibraryEntries(module: module, rev: history.revisions.last?.rev, by: "agent", proposals: [
            LibraryProposal(body: body(seed), name: "Function\(seed)", kind: "edk2", address: "0x1000",
                            entry: Data("{\"name\":\"Function\(seed)\"}".utf8))], take: .none)
        return try store.putAnalysis(
            module: ModuleIdentity(sha256: module, size: 1, name: "M", kind: "PE32", language: "x86:LE:64:default",
                                   imageBase: "0x0", phase: nil),
            recipe: AnalysisRecipe(id: "r1", exporter: 1, ghidra: "12", script: "ExportCode.java"), artifact: artifact,
            reading: AnalysisReading(rev: history.revisions.last!.rev, review: review))
    }

    private var manifestURL: URL { store.manifestURL(store.analyses().first!.key!) }

    func testADraftAnswersAsWrittenAndTheFolderStays() throws {
        try write(to: store, "one", body: 1)
        let before = tree
        let draft = store.drafting()
        let made = try write(to: draft, "two", body: 2)
        XCTAssertEqual(tree, before)
        XCTAssertEqual(try draft.reviewHistory(module: module)?.revisions.map(\.rev), [1, 2])
        XCTAssertEqual(try draft.analysis(module: module), made)
        XCTAssertEqual(draft.analyses(), [made])
        XCTAssertEqual(try draft.libraryIndex().entries.count, 2)
        XCTAssertEqual(try draft.object(made.artifact.sha256), Data("{\"functions\":[],\"text\":\"two\"}".utf8))
        XCTAssertEqual(try store.libraryIndex().entries.count, 1)
        XCTAssertThrowsError(try store.object(made.artifact.sha256))
    }

    func testACommittedDraftIsWhatWritingGives() throws {
        try write(to: store, "one", body: 1)
        let draft = store.drafting()
        let made = try write(to: draft, "two", body: 2)
        var listed: [StagedFile] = []
        XCTAssertTrue(try draft.commitDraft(id: "a", last: manifestURL, journal: { files, _ in listed = files; return try journal(files) }))
        XCTAssertEqual(listed.last?.path.hasPrefix("analyses/"), true, "a reader's way in goes last")
        XCTAssertEqual(store.analyses(), [made])
        XCTAssertEqual(try store.libraryIndex().entries.count, 2)
        XCTAssertEqual(try store.reviewHistory(module: module)?.revisions.count, 2)
        try store.deleteJournal(id: "a")
        XCTAssertEqual(store.verify(), [])
        XCTAssertFalse(tree.keys.contains { $0.hasPrefix("/private/journal/") })
    }

    /// Stopped after any file, the rest is set in from the journal, and
    /// setting in twice changes nothing.
    func testACommitStoppedAnywhereIsFinishedFromItsJournal() throws {
        try write(to: store, "one", body: 1)
        var position = 0, count = 1
        while position <= count {
            let draft = store.drafting()
            let made = try write(to: draft, "round \(position)", body: UInt64(10 + position))
            var listed: [StagedFile] = []
            XCTAssertThrowsError(try draft.commitDraft(
                id: "a", last: manifestURL, journal: { files, _ in listed = files; return try journal(files) },
                after: { done, of in count = of; if done == position { throw Stopped() } }))
            if position < count { XCTAssertNotEqual(store.analyses(), [made], "the old revision until the last file") }
            // The next writer finishes it before it writes.
            try store.withLock { XCTAssertEqual(store.analyses(), [made]) }
            let finished = tree
            try store.settleStages()
            XCTAssertEqual(tree, finished)
            XCTAssertEqual(store.analyses(), [made])
            XCTAssertEqual(try store.libraryIndex().entries.count, position + 2)
            try store.deleteJournal(id: "a")
            XCTAssertEqual(store.verify(), [])
            position += 1
        }
        XCTAssertGreaterThan(count, 2)
    }

    /// What was decided on ground that moved is not written: a file changed, a
    /// file that was not there, a folder with one more.
    func testADraftOfAnEarlierStoreIsNotCommitted() throws {
        try write(to: store, "one", body: 1)
        func decided(_ read: (ContentStore) throws -> Void, _ change: () throws -> Void) throws -> Bool {
            let draft = store.drafting()
            try read(draft)
            _ = try draft.putObject(Data("decided \(UUID())".utf8))
            try change()
            let before = tree
            let done = try draft.commitDraft(id: "b", last: nil, journal: { _, _ in Data("{}".utf8) })
            if done { try store.deleteJournal(id: "b") } else { XCTAssertEqual(tree, before) }
            return done
        }
        XCTAssertTrue(try decided({ _ = try $0.libraryIndex() }, {}))
        XCTAssertFalse(try decided({ _ = try $0.libraryIndex() }, { try write(to: store, "two", body: 2) }))
        let other = SHA256Digest(data: Data("other".utf8))
        XCTAssertFalse(try decided({ _ = try $0.reviewHistory(module: other) }, {
            try store.atomicWrite(try store.encoder.encode(ReviewHistory(module: other)), to: store.reviewHistoryURL(other))
        }))
        let third = SHA256Digest(data: Data("third".utf8))
        XCTAssertFalse(try decided({ _ = $0.reviewHistories() }, {
            try store.atomicWrite(try store.encoder.encode(ReviewHistory(module: third)), to: store.reviewHistoryURL(third))
        }))
        XCTAssertTrue(try decided({ _ = try $0.libraryIndex() }, {
            let fourth = SHA256Digest(data: Data("fourth".utf8))
            try store.atomicWrite(try store.encoder.encode(ReviewHistory(module: fourth)), to: store.reviewHistoryURL(fourth))
        }), "what was not read does not count")
    }

    /// A program that takes no lock wrote between: its file stays, the publish
    /// is put aside, and the store goes on.
    func testAFileWrittenPastTheLockIsNotOverwritten() throws {
        try write(to: store, "one", body: 1)
        let draft = store.drafting()
        try write(to: draft, "two", body: 2)
        XCTAssertThrowsError(try draft.commitDraft(id: "a", last: manifestURL, journal: { files, _ in try journal(files) },
                                                   after: { _, _ in throw Stopped() }))
        var index = try store.libraryIndex()
        index.entries[body(1).key]?.name = "Elsewhere"
        let written = try store.encoder.encode(index)
        try written.write(to: store.libraryIndexURL)
        try write(to: store, "three", body: 3)
        XCTAssertEqual(try store.libraryIndex().entries[body(1).key]?.name, "Elsewhere")
        XCTAssertEqual(try store.libraryIndex().entries.count, 2)
        XCTAssertEqual(try store.journals().count, 0)
        XCTAssertFalse(store.hasStage(id: "a"))
        XCTAssertEqual(store.verify(), [])
    }

    /// A file written without being read, and an object that was there, are
    /// ground as well.
    func testWhatIsWrittenBlindAndAnObjectThatWasThereAreGround() throws {
        let file = store.reviewHistoryURL(module), kept = try store.putObject(Data("kept".utf8))
        var draft = store.drafting()
        try draft.atomicWrite(Data("mine".utf8), to: file)
        XCTAssertTrue(try draft.holdsGround())
        try store.atomicWrite(Data("theirs".utf8), to: file)
        XCTAssertFalse(try draft.holdsGround())
        draft = store.drafting()
        try draft.putObject(Data("kept".utf8))
        XCTAssertTrue(try draft.holdsGround())
        try FileManager.default.removeItem(at: store.objectURL(kept))
        XCTAssertFalse(try draft.holdsGround())
    }

    /// A change of the registry is one: stopped with its files half in their
    /// places, the next writer finishes it and its journal goes.
    func testAChangeOfSeveralFilesIsPutDownWhole() throws {
        try write(to: store, "one", body: 1)
        let id = body(1).key
        let taken = LibraryChange(action: .takeOut, id: id, reason: "no library function")
        let plan = store.drafting()
        try plan.changeLibrary(taken, by: "admin")
        XCTAssertNotNil(try store.libraryIndex().entries[id])
        struct Change: Encodable { var change = "a change"; var files: [StagedFile] }
        XCTAssertThrowsError(try plan.commitDraft(id: "change-1", last: nil, journal: { files, _ in
            XCTAssertGreaterThan(files.count, 1)
            return try JSONEncoder().encode(Change(files: files))
        }, after: { done, _ in if done == 1 { throw Stopped() } }))
        XCTAssertEqual(try store.journals().count, 1)
        try store.settleStages()
        XCTAssertNil(try store.libraryIndex().entries[id])
        XCTAssertEqual(try store.journals().count, 0)
        XCTAssertEqual(store.verify(), [])
    }

    /// What it was worked out from moved: it is worked out again, over what
    /// stands now.
    func testAChangeIsWorkedOutAgainWhenTheStoreMoved() throws {
        try write(to: store, "one", body: 1)
        var rounds = 0
        try store.changing("a change") { plan in
            rounds += 1
            var index = try plan.libraryIndex()
            if rounds == 1 { try write(to: store, "two", body: 2) }
            index.entries[body(1).key]?.name = "Renamed"
            try plan.atomicWrite(try plan.encoder.encode(index), to: plan.libraryIndexURL)
        }
        XCTAssertEqual(rounds, 2)
        XCTAssertEqual(Set(try store.libraryIndex().entries.values.map(\.name)).count, 2)
        XCTAssertEqual(try store.libraryIndex().entries[body(1).key]?.name, "Renamed")
    }

    func testAStageWithNoJournalIsDropped() throws {
        let kept = store.journalURL.appendingPathComponent("kept.files/x"), lost = store.journalURL.appendingPathComponent("lost.files/x")
        try store.atomicWrite(Data(), to: kept)
        try store.atomicWrite(Data(), to: lost)
        try store.putJournal(id: "kept", data: Data("{}".utf8))
        try store.dropOrphanedStages()
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lost.path))
    }
}
