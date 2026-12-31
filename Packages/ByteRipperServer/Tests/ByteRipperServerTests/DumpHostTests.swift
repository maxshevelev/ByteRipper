import AgentDocuments
import AgentKit
import Foundation
import UEFIImage
import XCTest
@testable import DumpHost

/// The documents the server holds (`Design/SERVER_HEADLESS_PLAN.md` §6):
/// uploads kept under their hash, snapshots, ids that survive a restart and
/// are never given to another file, and the limits.
@MainActor
final class DumpHostTests: XCTestCase {
    private var directory: URL!
    private var uploads: URL!
    private var file: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DumpHostTests-\(UUID().uuidString)", isDirectory: true)
        uploads = directory.appendingPathComponent("Server/Uploads", isDirectory: true)
        file = directory.appendingPathComponent("Server/documents.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func registry(limits: DumpLimits = DumpLimits()) async throws -> DocumentRegistry {
        let registry = DocumentRegistry(uploads: uploads, file: file, limits: limits)
        try await registry.restore()
        return registry
    }

    /// Uploads a synthetic dump, `marker` making its bytes its own.
    @discardableResult
    private func upload(_ registry: DocumentRegistry, _ name: String, marker: UInt8 = 0) async throws -> String {
        try await registry.upload(SyntheticDump.image(marker: marker), name: name)
    }

    private func state(_ registry: DocumentRegistry, _ id: String) -> String {
        switch registry.rows.first(where: { $0.id == id })?.state {
        case .open?: return "open"
        case .missing(let reason)?: return reason.message
        case nil: return "none"
        }
    }

    /// `XCTAssertThrowsError` for a call that awaits: the autoclosure it takes
    /// cannot be async.
    private func assertThrows(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("\(what) did not throw", file: file, line: line)
        } catch {}
    }

    func testADocumentIsReadIntoATree() async throws {
        let registry = try await registry()
        let id = try await upload(registry, "board.bin")
        let host = try XCTUnwrap(registry.rows.first?.host)
        XCTAssertEqual(id, "d1")
        XCTAssertEqual(host.contentSize, 0x1000)
        let tree = try XCTUnwrap(host.uefiTree())
        await withCheckedContinuation { continuation in tree.whenReady { continuation.resume() } }
        XCTAssertFalse(tree.rootNodes.isEmpty, "the volume is read")
        XCTAssertTrue(tree === host.uefiTree(), "the tree lives with the document")
    }

    /// Ids come from `next_id`: a deleted document's id is not given to the
    /// next upload, before or after a restart, and bytes still open answer
    /// the id they have.
    func testAnIdIsNeverGivenToAnotherFile() async throws {
        var registry = try await registry()
        try await upload(registry, "a.bin", marker: 1)
        let second = try await upload(registry, "b.bin", marker: 2)
        try registry.delete(second)
        let third = try await upload(registry, "c.bin", marker: 3)
        XCTAssertEqual(third, "d3", "the deleted document's id is not given to the third")

        registry = try await self.registry()
        XCTAssertEqual(registry.rows.map(\.id), ["d1", "d3"])
        let fourth = try await upload(registry, "d.bin", marker: 4)
        XCTAssertEqual(fourth, "d4")
        let again = try await upload(registry, "a again.bin", marker: 1)
        XCTAssertEqual(again, "d1", "open bytes answer their id")
        let deleted = try await upload(registry, "b again.bin", marker: 2)
        XCTAssertEqual(deleted, "d5", "a deleted document's bytes come back under a new id")
    }

    /// An upload is kept under its hash, 0600, under the name it was given;
    /// and its copy is deleted with it.
    func testAnUploadIsNamedByItsHash() async throws {
        let registry = try await registry()
        let data = SyntheticDump.image(marker: 7)
        let id = try await registry.upload(data, name: "../../etc/board.bin")
        let row = try XCTUnwrap(registry.rows.first)
        XCTAssertEqual(row.path.lastPathComponent, row.sha256)
        XCTAssertEqual(row.name, "../../etc/board.bin", "the name is shown, never a path")
        XCTAssertTrue(row.uploaded)
        let mode = try FileManager.default.attributesOfItem(atPath: row.path.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(registry.rows.count, 1)

        try registry.delete(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: row.path.path))

        var small = DumpLimits()
        small.uploadBytes = 16
        let narrow = try await self.registry(limits: small)
        await assertThrows("an upload past its own limit") { try await narrow.upload(data, name: "big") }
    }

    private func files() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: uploads.path))
    }

    /// The uploads no row names go at the next start; a row that is listed and
    /// not served keeps its file, and so does a file the server did not name.
    func testUploadsNoDocumentNamesAreDeletedAtStart() async throws {
        let first = try await registry()
        try await upload(first, "a.bin", marker: 1)
        try await upload(first, "b.bin", marker: 2)
        let kept = Set(first.rows.map(\.sha256))
        let orphan = String(repeating: "ab", count: 32)
        try Data([1]).write(to: uploads.appendingPathComponent(orphan))
        try Data([1]).write(to: uploads.appendingPathComponent("notes.txt"))

        var limits = DumpLimits()
        limits.documents = 1
        let again = DocumentRegistry(uploads: uploads, file: file, limits: limits)
        try again.load()
        let swept = try await again.openLoaded()
        XCTAssertEqual(swept, [orphan])
        XCTAssertEqual(try files(), kept.union(["notes.txt"]))
        XCTAssertNil(again.rows[1].host, "the second is past the limit and listed still")
    }

    /// Limits changed while the server runs: raised, the document they kept
    /// closed opens under its id; lowered, nothing open is closed.
    func testChangedLimitsOpenWhatTheyKeptClosedAndCloseNothing() async throws {
        let first = try await registry()
        try await upload(first, "a.bin", marker: 1)
        try await upload(first, "b.bin", marker: 2)
        var limits = DumpLimits()
        limits.documents = 1
        let one = limits
        let narrow = try await registry(limits: one)
        XCTAssertNil(narrow.rows[1].host)
        try await narrow.setLimits { DumpLimits() }
        XCTAssertEqual(narrow.rows.map { state(narrow, $0.id) }, ["open", "open"])
        XCTAssertEqual(narrow.rows.map(\.id), first.rows.map(\.id))
        try await narrow.setLimits { one }
        XCTAssertEqual(narrow.rows.map { state(narrow, $0.id) }, ["open", "open"])
        await assertThrows("a third past the limit") { try await self.upload(narrow, "c.bin", marker: 3) }
    }

    /// A list moved aside, as a start refused over an unreadable one advises,
    /// does not take the dumps with it.
    func testAnEmptyListDeletesNoUploads() async throws {
        try await upload(try await registry(), "a.bin", marker: 1)
        try FileManager.default.removeItem(at: file)
        for _ in 0..<2 { _ = try await registry() }
        XCTAssertEqual(try files().count, 1)
    }

    /// Two rows of the same bytes share one file: it goes with the last.
    func testAFileGoesWithItsLastRow() async throws {
        var limits = DumpLimits()
        limits.documents = 1
        let first = try await registry()
        try await upload(first, "a.bin", marker: 1)
        try await upload(first, "b.bin", marker: 2)
        let sha256 = first.rows[1].sha256
        let narrow = try await registry(limits: limits)
        try narrow.delete("d1")
        let twice = try await upload(narrow, "b again.bin", marker: 2)
        XCTAssertEqual(twice, "d3")
        try narrow.delete("d2")
        XCTAssertEqual(try files(), [sha256])
        try narrow.delete("d3")
        XCTAssertEqual(try files(), [])
    }

    /// A document renamed keeps its uploaded file's name, which is what a
    /// module made from it recorded.
    func testARenamedDocumentKeepsItsFileName() async throws {
        let registry = try await registry()
        let id = try await upload(registry, "a.bin")
        try registry.describe(id, name: "Board", note: nil)
        XCTAssertEqual(registry.rows[0].file, "a.bin")
        try registry.describe(id, name: "Board 2", note: nil)
        XCTAssertEqual(registry.rows[0].file, "a.bin")
        try registry.describe(id, name: "a.bin", note: nil)
        XCTAssertNil(registry.rows[0].file)
    }

    /// The server's folder moved — to another path, another machine — keeps
    /// its documents: an upload is found by its hash in the new folder.
    func testAMovedFolderKeepsItsUploads() async throws {
        let first = try await registry()
        let id = try await upload(first, "board.bin", marker: 7)
        let moved = uploads.deletingLastPathComponent().appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        let newUploads = moved.appendingPathComponent("Uploads", isDirectory: true)
        let newFile = moved.appendingPathComponent("documents.json")
        try FileManager.default.moveItem(at: uploads, to: newUploads)
        try FileManager.default.copyItem(at: file, to: newFile)
        let again = DocumentRegistry(uploads: newUploads, file: newFile)
        try await again.restore()
        XCTAssertEqual(try again.resolve(id).label, "board.bin")
        XCTAssertTrue(again.rows[0].path.path.hasPrefix(newUploads.path))
    }

    /// A document is called by a short name and carries a note; the uploaded
    /// file's own name is kept beside a name that differs. Both survive a
    /// restart, are changed by `describe`, and reach an agent.
    func testADocumentHasANameAndANote() async throws {
        var registry = try await registry()
        let id = try await registry.upload(SyntheticDump.image(marker: 1), name: "  NM-D711 BIOS working ",
                                           file: "SPI_W25Q256.bin", note: "Lenovo Legion 5 Pro NM-D711 / BIOS")
        XCTAssertEqual(registry.rows[0].name, "NM-D711 BIOS working")
        XCTAssertEqual(registry.rows[0].file, "SPI_W25Q256.bin")
        XCTAssertEqual(registry.rows[0].note, "Lenovo Legion 5 Pro NM-D711 / BIOS")
        let same = try await registry.upload(SyntheticDump.image(marker: 2), name: "a.bin", file: "a.bin", note: "  ")
        XCTAssertNil(registry.rows[1].file, "a file named as the document is not repeated")
        XCTAssertNil(registry.rows[1].note, "a blank note is none")

        registry = try await self.registry()
        XCTAssertEqual(registry.rows[0].name, "NM-D711 BIOS working")
        XCTAssertEqual(registry.rows[0].note, "Lenovo Legion 5 Pro NM-D711 / BIOS")
        try registry.describe(id, name: "NM-D711 BIOS orig", note: nil)
        XCTAssertEqual(registry.rows[0].name, "NM-D711 BIOS orig")
        XCTAssertEqual(registry.rows[0].note, "Lenovo Legion 5 Pro NM-D711 / BIOS", "nil leaves the note")
        XCTAssertEqual(try registry.resolve(id).label, "NM-D711 BIOS orig", "an agent sees the new name")
        try registry.describe(id, name: nil, note: "")
        XCTAssertNil(registry.rows[0].note, "an empty note removes it")
        XCTAssertThrowsError(try registry.describe(id, name: " ", note: nil), "a name is never empty")
        XCTAssertThrowsError(try registry.describe(same, name: nil, note: String(repeating: "x", count: 2001)))
        await assertThrows("an upload without a name") {
            try await registry.upload(SyntheticDump.image(marker: 3), name: "")
        }
    }

    /// A row an earlier build opened by path is listed, keeps its id and is
    /// not opened: the server serves uploads only. Delete retires it.
    func testARowOpenedByPathIsNotServed() async throws {
        let registry = try await registry()
        try await upload(registry, "a.bin", marker: 1)
        let outside = directory.appendingPathComponent("board.bin")
        try SyntheticDump.image(marker: 2).write(to: outside)
        var saved = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(contentsOf: file)) as? [String: Any])
        var documents = try XCTUnwrap(saved["documents"] as? [[String: Any]])
        var row = documents[0]
        row["id"] = "d2"
        row["path"] = outside.path
        row["uploaded"] = false
        row["missing"] = ["rootMissing": ["_0": "/Volumes/gone"]]
        documents.append(row)
        saved["documents"] = documents
        saved["next_id"] = 3
        try JSONSerialization.data(withJSONObject: saved).write(to: file)

        let restored = try await self.registry()
        XCTAssertEqual(state(restored, "d1"), "open")
        XCTAssertEqual(state(restored, "d2"), MissingReason.notUploaded.message)
        XCTAssertThrowsError(try restored.resolve("d2")) { error in
            let message = (error as? AgentToolError)?.message ?? ""
            XCTAssertTrue(message.contains("upload it again"), message)
        }
        try restored.delete("d2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "a file outside the uploads is never touched")
        XCTAssertEqual(restored.rows.map(\.id), ["d1"])
    }

    /// An upload whose copy went keeps its id as a missing row until it is
    /// deleted.
    func testAGoneUploadKeepsItsIdUntilDeleted() async throws {
        var registry = try await registry()
        try await upload(registry, "a.bin")
        try FileManager.default.removeItem(at: registry.rows[0].path)
        registry = try await self.registry()
        XCTAssertEqual(state(registry, "d1"), MissingReason.gone.message)
        try registry.delete("d1")
        let again = try await upload(registry, "a.bin")
        XCTAssertEqual(again, "d2", "the deleted id is retired, the next is new")
    }

    /// Rows are restored in their stored order and each is admitted if the
    /// limits allow; the one that does not fit stays missing with the limit
    /// named, and the order decides which.
    func testTheLimitsAndTheOrderDecideWhatOpens() async throws {
        var limits = DumpLimits()
        limits.documents = 1
        var registry = try await registry()
        try await upload(registry, "a.bin", marker: 1)
        try await upload(registry, "b.bin", marker: 2)

        registry = try await self.registry(limits: limits)
        XCTAssertEqual(state(registry, "d1"), "open")
        XCTAssertEqual(state(registry, "d2"), MissingReason.limit("the limit of 1 open documents").message)
        await assertThrows("uploading past the document limit") {
            try await self.upload(registry, "c.bin", marker: 3)
        }

        try registry.reorder(["d2", "d1"])
        registry = try await self.registry(limits: limits)
        XCTAssertEqual(state(registry, "d2"), "open")
        XCTAssertEqual(state(registry, "d1"), MissingReason.limit("the limit of 1 open documents").message)

        limits.documents = 8
        limits.openBytes = 0x1800
        registry = try await self.registry(limits: limits)
        XCTAssertEqual(state(registry, "d1"), MissingReason.limit("the limit of 6144 bytes of open documents").message)
    }

    /// No focus on a server: one open document is implied, several must be
    /// named.
    func testSeveralOpenMustBeNamed() async throws {
        let registry = try await registry()
        XCTAssertThrowsError(try registry.resolve(nil))
        try await upload(registry, "a.bin", marker: 1)
        XCTAssertEqual(try registry.resolve(nil).id, "d1")
        try await upload(registry, "b.bin", marker: 2)
        XCTAssertThrowsError(try registry.resolve(nil))
    }

    /// A `documents.json` that cannot be read stops the start rather than
    /// handing its ids out again.
    func testAnUnreadableFileIsNotStartedFromEmpty() async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        await assertThrows("starting from an unreadable file") { _ = try await self.registry() }
    }

    /// The invariant decision 10 states is kept against the file itself: an id
    /// named twice, or a `next_id` already passed, stops the start rather
    /// than handing a live id to the next document.
    func testAFileThatWouldReuseAnIdIsRefused() async throws {
        try await upload(try await registry(), "a.bin")
        var saved = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(contentsOf: file)) as? [String: Any])
        var documents = try XCTUnwrap(saved["documents"] as? [[String: Any]])
        documents.append(documents[0])
        saved["documents"] = documents
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        await assertThrows("starting from a file that names an id twice") { _ = try await self.registry() }

        documents.removeLast()
        saved["documents"] = documents
        saved["next_id"] = 1
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        let registry = try await self.registry()
        let next = try await upload(registry, "b.bin", marker: 2)
        XCTAssertEqual(next, "d2", "next_id below the rows is raised past them")
    }

    /// Listing the saved rows reads none of their files, so a read nobody
    /// answers holds up neither the listing nor what is saved meanwhile.
    func testLoadingListsTheRowsWithoutReadingThem() async throws {
        let first = try await registry()
        try await upload(first, "a.bin", marker: 1)
        try await upload(first, "b.bin", marker: 2)
        try await upload(first, "c.bin", marker: 3)

        let registry = DocumentRegistry(uploads: uploads, file: file)
        let held = HeldReads()
        registry.reader = { await held.read($0) }
        try registry.load()
        XCTAssertEqual(registry.rows.map(\.id), ["d1", "d2", "d3"])
        XCTAssertEqual(state(registry, "d2"), MissingReason.opening.message)

        let opening = Task { try await registry.openLoaded() }
        await held.untilHeld()
        XCTAssertThrowsError(try registry.resolve("d1")) {
            XCTAssertTrue("\($0)".contains("still being opened"), "\($0)")
        }
        // A row deleted during the read stays deleted.
        try registry.delete("d2")
        held.release()
        try await opening.value
        XCTAssertEqual(registry.rows.map(\.id), ["d1", "d3"])
        XCTAssertEqual(state(registry, "d1"), "open")
        XCTAssertEqual(state(registry, "d3"), "open")
    }

    /// Uploads wait for each other: the same bytes twice at once are one id,
    /// and two at once cannot both take the last place under a limit.
    func testUploadsAtOnceAreOneAtATime() async throws {
        var limits = DumpLimits()
        limits.documents = 2
        let registry = try await registry(limits: limits)
        let held = HeldReads()
        registry.reader = { await held.read($0) }

        let first = Task { try await self.upload(registry, "a.bin", marker: 1) }
        await held.untilHeld()
        let second = Task { try await self.upload(registry, "a copy.bin", marker: 1) }
        let third = Task { try await self.upload(registry, "b.bin", marker: 2) }
        let fourth = Task { try await self.upload(registry, "c.bin", marker: 3) }
        for _ in 0..<10 { await Task.yield() }
        held.release()

        let id = try await first.value
        let again = try await second.value
        XCTAssertEqual(again, id, "the same bytes are one id")
        _ = try await third.value
        await assertThrows("a third document past the limit of two") { _ = try await fourth.value }
        XCTAssertEqual(registry.rows.count, 2)
    }
}

/// A reader that holds each read until it is let go, so a test can act while
/// a change waits between its `stat` and its bytes.
@MainActor
private final class HeldReads {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var held: CheckedContinuation<Void, Never>?
    private var released = false

    func read(_ url: URL) async -> Data? {
        if !released {
            await withCheckedContinuation { continuation in
                waiting.append(continuation)
                held?.resume()
                held = nil
            }
        }
        return try? Data(contentsOf: url)
    }

    /// Returns once a read is being held.
    func untilHeld() async {
        guard waiting.isEmpty else { return }
        await withCheckedContinuation { held = $0 }
    }

    /// Lets every held read go, and every later one through.
    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
