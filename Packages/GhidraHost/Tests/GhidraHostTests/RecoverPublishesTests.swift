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
        // Not JSON; then one whose next step has nothing to work on; then one
        // with a step left that can be done.
        try store.putJournal(id: "1-unreadable", data: Data("{".utf8))
        var failing = journal("2-failing", object: object)
        failing.done = [.library]
        try store.putJournal(id: failing.id, data: try JSONEncoder().encode(failing))
        var good = journal("3-good", object: object)
        good.decided = object
        good.done = PublishJournal.Step.store.filter { $0 != .typeVersion }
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
        XCTAssertTrue(after.storeDone)
        let unfinished = await host.unfinished
        XCTAssertEqual(unfinished.mapValues(\.step), [good.module: "marks"])
    }
}
