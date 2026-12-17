import Foundation
import ServerDatabase
import XCTest
@testable import GhidraHost

/// The books' move from the JSON files an earlier build kept into the
/// server's database.
final class ReviewBooksTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewBooksTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private let module = String(repeating: "ab", count: 32)
    private let verifier = TicketBook.Caller(author: "Verifier", holder: "token mac")

    /// What an earlier build would have on disk.
    private func writeEarlier() async throws -> ([IssueBook.Issue], [TicketBook.Ticket], [TypeProposalBook.Proposal]) {
        let other = folder.appendingPathComponent("other")
        let books = try ReviewBooks(in: other)
        let first = try await books.issues.report(.init(tool: "ghidra_type", expected: "a/b «ж»"), by: "token mac")
        let second = try await books.issues.report(.init(tool: "ghidra_data", expected: "y"), by: "local MCP")
        let ticket = try await books.tickets.add(.init(severity: .wrong, text: "x"), module: module, name: "Pei",
                                                 reviewer: nil, by: verifier)
        let proposal = try await books.typeProposals.propose(
            .init(module: module, name: "Pei", bits: "Ia32", names: ["A"], moduleC: ["A": "1"], sharedC: ["A": "2"],
                  origins: [:]), reason: "read at +4", by: verifier)
        try IssueBook.encoder.encode([first, second]).write(to: folder.appendingPathComponent("issues.json"))
        try TicketBook.encoder.encode([ticket]).write(to: folder.appendingPathComponent("tickets.json"))
        try TicketBook.encoder.encode([proposal]).write(to: folder.appendingPathComponent("type-proposals.json"))
        return ([second, first], [ticket], [proposal])
    }

    func testTheFilesAreTakenInWholeAndOnlyOnce() async throws {
        let earlier = try await writeEarlier()
        let books = try ReviewBooks(database: testDatabase(in: folder), earlier: folder)
        let issues = await books.issues.list(all: true)
        XCTAssertEqual(issues, earlier.0)
        let tickets = await books.tickets.list()
        XCTAssertEqual(tickets, earlier.1)
        let proposals = await books.typeProposals.list()
        XCTAssertEqual(proposals, earlier.2)
        for name in ["issues.json", "tickets.json", "type-proposals.json"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "\(name) is left")
        }
        // Taken off the board, it does not come back, not even from a file a
        // server stopped before it was deleted has left.
        let leftover = folder.appendingPathComponent("tickets.json")
        try TicketBook.encoder.encode(earlier.1).write(to: leftover)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: leftover.path)
        _ = try await books.tickets.remove(module: module)
        _ = try await books.issues.resolve(issues[0].id, by: "console", note: "done")
        let again = try ReviewBooks(database: testDatabase(in: folder), earlier: folder)
        let left = await again.tickets.list()
        XCTAssertEqual(left, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("tickets.json").path))
        // One an older build wrote here since is in no database: it stays.
        try TicketBook.encoder.encode(earlier.1).write(to: leftover)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 3600)],
                                              ofItemAtPath: leftover.path)
        _ = try ReviewBooks(database: testDatabase(in: folder), earlier: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: leftover.path))
        let moved = await again.issues.list(all: true)
        XCTAssertEqual(moved.map(\.id), issues.map(\.id), "in the order they were reported")
        XCTAssertEqual(moved.first?.status, .awaitingConfirmation)
    }

    /// A board that does not read is said, not shown empty, and is taken in
    /// once it has been put right.
    func testAFileThatDoesNotReadIsAnErrorAndNotAnEmptyBoard() async throws {
        let earlier = try await writeEarlier()
        let file = folder.appendingPathComponent("tickets.json")
        let whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)
        XCTAssertThrowsError(try ReviewBooks(database: testDatabase(in: folder), earlier: folder)) {
            XCTAssertTrue("\($0)".contains("tickets.json"), "\($0)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "what did not read stays")
        try whole.write(to: file)
        let tickets = try await ReviewBooks(database: testDatabase(in: folder), earlier: folder).tickets.list()
        XCTAssertEqual(tickets, earlier.1)
    }
}
