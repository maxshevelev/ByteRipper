import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The journals a stopped server left are each finished on their own: one that
/// cannot be is named and stays, and the publishes after it are finished.
final class RecoverPublishesTests: XCTestCase {
    private func journal(_ name: String, object: SHA256Digest) -> PublishJournal {
        let module = SHA256Digest(data: Data(name.utf8))
        return PublishJournal(
            id: name, module: module, by: "agent", startedAt: "2026-12-13T05:41:06Z", planned: 1, reviewed: true,
            takeTypeConflicts: false, take: .none, offered: [], exported: object, document: object,
            description: object,
            identity: ModuleIdentity(sha256: module, size: 1, name: name, kind: "PE32", language: "x86",
                                     imageBase: "0x0", phase: "dxe", ec: nil),
            recipe: AnalysisRecipe(id: "code-v14", exporter: 14, ghidra: "12.2", script: "ExportCode.java"),
            source: SourceIdentity(path: nil, document: nil, node: nil), replace: false, typeConflicts: [],
            typeConflictsTaken: [], typeConflictOrigins: [:])
    }

    func testAJournalThatFailsDoesNotStopTheOnesAfterIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecoverPublishesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let object = SHA256Digest(data: Data("object".utf8))
        // Not JSON; then one that names no files, as before the store's form 2;
        // then one whose files are in their places.
        try store.putJournal(id: "1-unreadable", data: Data("{".utf8))
        let failing = journal("2-failing", object: object)
        try store.putJournal(id: failing.id, data: try JSONEncoder().encode(failing))
        var good = journal("3-good", object: object)
        good.decided = object
        good.files = []
        try store.putJournal(id: good.id, data: try JSONEncoder().encode(good))

        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects")),
                              writer: store)
        let recovered = try await host.recoverPublishes()

        XCTAssertEqual(recovered.finished, 1)
        XCTAssertEqual(recovered.failed.count, 2, "\(recovered.failed)")
        XCTAssertTrue(recovered.failed.last?.hasPrefix("2-failing") == true, "\(recovered.failed)")
        let left = try store.journals()
        XCTAssertEqual(left.map(\.id), ["1-unreadable", "2-failing", "3-good"], "each waits for its module's owner or a person")
        let after = try JSONDecoder().decode(PublishJournal.self, from: try XCTUnwrap(left.last).data)
        XCTAssertTrue(after.did(.files))
        let unfinished = await host.unfinished
        XCTAssertEqual(unfinished.mapValues(\.step), [good.module: "marks"])
    }

    /// TOOL_CONTRACTS §16.1 L2: a proposal a stored publish names is applied,
    /// whatever step of that publish is still to follow.
    func testAProposalAStoredPublishNamesIsAppliedNotClosed() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecoverPublishesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   books: try ReviewBooks(in: directory)), writer: store)
        let book = try XCTUnwrap(host.typeProposals)
        var stored = journal("packing", object: SHA256Digest(data: Data("object".utf8)))
        var draft = TypeProposalBook.Draft(module: stored.module.hex, name: "packing", bits: "X64", names: ["S"],
                                           moduleC: ["S": "new"], sharedC: ["S": "old"], origins: [:])
        draft.taken = true
        let proposal = try await book.propose(draft, reason: "read", by: .init(author: "Reviewer", holder: "one"))
        _ = try await book.force(proposal.id, agree: true, note: nil, by: "administrator")
        let waiting = await host.proposalsWaiting(stored.module)
        XCTAssertEqual(waiting.map(\.id), [proposal.id])

        stored.typeProposals = [proposal.id]
        try store.putJournal(id: stored.id, data: try JSONEncoder().encode(stored))
        let after = await host.proposalsWaiting(stored.module)
        XCTAssertEqual(after, [])
        let dry = try await host.settleProposals(stored.module, dry: true)
        XCTAssertEqual(dry.closed, [])
        let untouched = await book.proposal(proposal.id)
        XCTAssertEqual(untouched?.state, .agreed, "a dry run writes nothing")
        let settled = try await host.settleProposals(stored.module, dry: false)
        XCTAssertEqual(settled.closed, [])
        let applied = await book.proposal(proposal.id)
        XCTAssertEqual(applied?.state, .applied)
        let journals = try store.journals()
        XCTAssertEqual(journals.map(\.id), [stored.id], "its other steps are still to follow")
    }
}
