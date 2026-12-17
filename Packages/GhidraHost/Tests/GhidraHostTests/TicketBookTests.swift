import AgentKit
import Foundation
import XCTest
@testable import GhidraHost

/// The review board: one ticket per module, remarks with their own authors,
/// closed only by a verifier other than the reviewer and only with nothing
/// left open, opened again by a new remark, and overruled by an administrator.
final class TicketBookTests: XCTestCase {
    private var folder: URL!
    private let module = String(repeating: "ab", count: 32)
    private let reviewer = TicketBook.Caller(author: "Reviewer · devex-macbook", holder: "token devex-macbook")
    private let verifier = TicketBook.Caller(author: "Verifier · devex-macbook", holder: "token devex-macbook")
    private let reviewManager = TicketBook.Caller(author: "Review Manager", holder: "local MCP")

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TicketBookTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testRemarksFromTwoAuthorsShareTheModulesOneTicketAndOutliveTheBook() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        _ = try await book.add(.init(severity: .wrong, text: "the plate says EFI_NOT_FOUND, the code returns 0x0E",
                                     function: "ReadPolicy", address: "0x9A01234", revision: 3),
                               module: module, name: "TcgPei", reviewer: reviewer.author, by: verifier)
        let ticket = try await book.add(.init(severity: .cosmetic, text: "typo in the plate"),
                                        module: module.uppercased(), name: nil, reviewer: nil, by: reviewManager)
        XCTAssertEqual(ticket.remarks.map(\.author), ["Verifier · devex-macbook", "Review Manager"])
        XCTAssertEqual(ticket.name, "TcgPei")
        XCTAssertEqual(ticket.state, "open")
        let again = try await TicketBook(database: testDatabase(in: folder)).ticket(module)
        XCTAssertEqual(again, ticket)
    }

    /// A person's tickets are those their agents wrote in, and those of the
    /// modules their agents review, whoever raised the remark.
    func testTicketsAreFoundByTheHoldersThatHadAPartInThem() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        let answered = String(repeating: "cd", count: 32), other = String(repeating: "ef", count: 32)
        try await book.noteReviewer(module, name: "TcgPei", author: "Reviewer", holder: "token ada/mac")
        _ = try await book.add(.init(severity: .wrong, text: "x"), module: module, name: nil, reviewer: nil, by: reviewManager)
        let remark = try await book.add(.init(severity: .wrong, text: "x"), module: answered, name: nil, reviewer: nil,
                                        by: reviewManager).remarks[0].id
        _ = try await book.reply(module: answered, remark: remark, text: "done", status: .fixed, revision: nil,
                                 by: .init(author: "Reviewer", holder: "token ada/mac"))
        _ = try await book.add(.init(severity: .wrong, text: "x"), module: other, name: nil, reviewer: nil, by: verifier)

        let again = try TicketBook(database: testDatabase(in: folder))
        let adas = await again.list(of: ["token ada/mac"])
        XCTAssertEqual(Set(adas.map(\.module)), [module, answered])
        let verifiers = await again.list(of: [verifier.holder])
        XCTAssertEqual(verifiers.map(\.module), [other])
        let nobodys = await again.list(of: [])
        XCTAssertEqual(nobodys, [])
        // The tools' answer is what it was: the holder is the console's.
        let shown = String(decoding: try TicketBook.encoder.encode(adas.map(TicketBook.Listed.init)), as: UTF8.self)
        XCTAssertFalse(shown.contains("reviewer_holder"))
    }

    func testTheTicketClosesOnlyWithNothingLeftOpenAndNotByTheReviewer() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        var ticket = try await book.add(.init(severity: .wrong, text: "wrong offset"), module: module, name: "TcgPei",
                                        reviewer: reviewer.author, by: verifier)
        let id = try XCTUnwrap(ticket.remarks.first?.id)
        await assertRefused(409) { _ = try await book.close(module: self.module, name: nil, reviewer: nil, note: nil, by: self.verifier) }

        ticket = try await book.reply(module: module, remark: id, text: "retyped", status: .fixed, revision: 4, by: reviewer)
        XCTAssertEqual(ticket.remarks[0].status, .fixed)
        await assertRefused(409, "a fix is not yet verified") {
            _ = try await book.close(module: self.module, name: nil, reviewer: nil, note: nil, by: self.verifier)
        }
        await assertRefused(409, "the reviewer verifies its own fix") {
            _ = try await book.reply(module: self.module, remark: id, text: nil, status: .verified, revision: nil, by: self.reviewer)
        }
        ticket = try await book.reply(module: module, remark: id, text: "reads right in rev 4", status: .verified,
                                      revision: nil, by: verifier)
        XCTAssertEqual(ticket.state, "settled")
        await assertRefused(409, "the reviewer closes its own ticket") {
            _ = try await book.close(module: self.module, name: nil, reviewer: nil, note: nil, by: self.reviewer)
        }
        ticket = try await book.close(module: module, name: nil, reviewer: nil, note: "all verified", by: verifier)
        XCTAssertEqual(ticket.state, "closed")
        XCTAssertEqual(ticket.closed?.by, "Verifier · devex-macbook")
        XCTAssertEqual(ticket.remarks[0].thread.map(\.status), [.fixed, .verified])
    }

    func testANewRemarkOpensAClosedModuleAgain() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        var ticket = try await book.close(module: module, name: "DebugMaskPei", reviewer: reviewer.author,
                                          note: "checked, nothing found", by: reviewManager)
        XCTAssertEqual(ticket.state, "closed")
        XCTAssertTrue(ticket.remarks.isEmpty)
        ticket = try await book.add(.init(severity: .misleading, text: "a later check: the loop bound is off by one"),
                                    module: module, name: nil, reviewer: nil, by: reviewManager)
        XCTAssertNil(ticket.closed)
        XCTAssertEqual(ticket.state, "open")
        XCTAssertEqual(ticket.reviewer, reviewer.author, "the reviewer the closing knew is kept")
    }

    func testADeclineOrAnAnswerSaysWhyAndEveryCallNamesItsAgent() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        let ticket = try await book.add(.init(severity: .cosmetic, text: "x"), module: module, name: nil,
                                        reviewer: reviewer.author, by: verifier)
        let id = ticket.remarks[0].id
        await assertRefused(400) {
            _ = try await book.reply(module: self.module, remark: id, text: " ", status: .wontfix, revision: nil, by: self.reviewer)
        }
        await assertRefused(400) {
            _ = try await book.add(.init(severity: .wrong, text: "y"), module: self.module, name: nil, reviewer: nil,
                                   by: .init(author: " ", holder: "local MCP"))
        }
        await assertRefused(400) {
            _ = try await book.add(.init(severity: .wrong, text: "y"), module: "TcgPei", name: nil, reviewer: nil, by: self.verifier)
        }
        await assertRefused(404) {
            _ = try await book.reply(module: self.module, remark: "nothere", text: "z", status: nil, revision: nil, by: self.verifier)
        }
    }

    func testTheReviewerTakingTheModuleIsWhoCannotClose() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        _ = try await book.add(.init(severity: .cosmetic, text: "x"), module: module, name: nil, reviewer: nil, by: reviewManager)
        try await book.noteReviewer(module, name: "TcgPei", author: "Analyzis")
        let ticket = try await book.ticket(module).map { $0 }
        XCTAssertEqual(ticket?.reviewer, "Analyzis")
        let other = String(repeating: "cd", count: 32)
        try await book.noteReviewer(other, name: "DxeCore", author: "Reviewer · devex-macbook")
        let unlisted = await book.list()
        XCTAssertEqual(unlisted.map(\.module), [module], "a ticket that only knows its reviewer is listed nowhere")
        let later = try await book.add(.init(severity: .wrong, text: "z"), module: other, name: nil, reviewer: nil, by: reviewManager)
        XCTAssertEqual(later.reviewer, "Reviewer · devex-macbook", "the reviewer noted before the first remark")
        let id = try XCTUnwrap(ticket?.remarks.first?.id)
        _ = try await book.reply(module: module, remark: id, text: "ok", status: .verified, revision: nil, by: reviewManager)
        await assertRefused(409) {
            _ = try await book.close(module: self.module, name: nil, reviewer: nil, note: nil,
                                     by: .init(author: "analyzis", holder: "local MCP"))
        }
        let closed = try await book.close(module: module, name: nil, reviewer: nil, note: nil, by: reviewManager)
        XCTAssertEqual(closed.state, "closed")
    }

    func testAnAdministratorSetsAnyStatusAndClosesWhateverTheRemarksHold() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        let ticket = try await book.add(.init(severity: .wrong, text: "x"), module: module, name: nil,
                                        reviewer: reviewer.author, by: verifier)
        var forced = try await book.force(module: module, remark: nil, status: nil, close: true, note: "out of scope", by: "admin")
        XCTAssertEqual(forced.state, "closed")
        XCTAssertEqual(forced.closed?.forced, true)
        forced = try await book.force(module: module, remark: ticket.remarks[0].id, status: .open, close: nil,
                                      note: "still wrong", by: "admin")
        XCTAssertEqual(forced.state, "open", "an open remark opens the ticket again")
        let listed = await book.list(state: "open", author: "verifier · devex-macbook")
        XCTAssertEqual(listed.map(\.module), [module])
        let none = await book.list(state: "closed")
        XCTAssertEqual(none, [])
    }

    /// A write on the board answers with the remark it wrote or moved and
    /// the ticket's counts, not every remark again.
    func testABoardWriteAnswersWithItsRemarkNotTheWholeTicket() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        _ = try await book.add(.init(severity: .wrong, text: String(repeating: "first ", count: 100)), module: module,
                               name: "TcgPei", reviewer: reviewer.author, by: verifier)
        let ticket = try await book.add(.init(severity: .cosmetic, text: "second"), module: module, name: nil,
                                        reviewer: nil, by: verifier)
        let data = try TicketBook.encoder.encode(TicketBook.Listed(ticket))
        func object(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let added = try object(GhidraTools.ticketWrite(data, remark: .last))
        XCTAssertEqual(added["remarks"] as? Int, 2)
        XCTAssertEqual(added["open_remarks"] as? Int, 2)
        XCTAssertEqual(added["state"] as? String, "open")
        XCTAssertEqual((added["remark"] as? [String: Any])?["text"] as? String, "second")
        XCTAssertFalse(String(decoding: GhidraTools.ticketWrite(data, remark: .last), as: UTF8.self).contains("first first"))

        let first = ticket.remarks[0].id
        let replied = try await book.reply(module: module, remark: first, text: "retyped", status: .fixed, revision: 4, by: reviewer)
        let answer = try object(GhidraTools.ticketWrite(try TicketBook.encoder.encode(TicketBook.Listed(replied)), remark: .id(first)))
        let remark = try XCTUnwrap(answer["remark"] as? [String: Any])
        XCTAssertEqual(remark["status"] as? String, "fixed")
        XCTAssertEqual(remark["replies"] as? Int, 1)
        XCTAssertEqual((remark["text"] as? String)?.count, 240)
        XCTAssertNil(remark["thread"])
        XCTAssertEqual((remark["last_reply"] as? [String: Any])?["text"] as? String, "retyped")
    }

    /// `ghidra_tickets` with a module answers every remark in a line — its
    /// text cut at 200 characters, its thread counted — and `verbose` the
    /// ticket whole.
    func testAModuleTicketReadsAsRemarkLinesUnlessVerbose() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        let ticket = try await book.add(.init(severity: .wrong, text: String(repeating: "first ", count: 100)),
                                        module: module, name: "TcgPei", reviewer: reviewer.author, by: verifier)
        let first = ticket.remarks[0].id
        let replied = try await book.reply(module: module, remark: first, text: "retyped", status: .fixed, revision: 4,
                                           by: reviewer)
        let data = try TicketBook.encoder.encode(TicketBook.Listed(replied))
        let summary = try XCTUnwrap(try JSONSerialization.jsonObject(with: GhidraTools.ticketSummary(data)) as? [String: Any])
        XCTAssertEqual(summary["state"] as? String, "open")
        XCTAssertEqual(summary["name"] as? String, "TcgPei")
        let remark = try XCTUnwrap((summary["remarks"] as? [[String: Any]])?.first)
        XCTAssertEqual(remark["id"] as? String, first)
        XCTAssertEqual(remark["severity"] as? String, "wrong")
        XCTAssertEqual(remark["status"] as? String, "fixed")
        XCTAssertEqual((remark["text"] as? String)?.count, 200)
        XCTAssertEqual(remark["replies"] as? Int, 1)
        XCTAssertNil(remark["thread"])
        XCTAssertFalse(String(decoding: GhidraTools.ticketSummary(data), as: UTF8.self).contains("retyped"))
        XCTAssertNotNil(summary["read"])

        // The tool's default answer is this summary; `verbose` is the ticket whole.
        let full = try JSONValue.parse(data)
        let lines = try GhidraTools.ticketsAnswer(full, module: true, verbose: false, arguments: AgentArguments([:]))
        XCTAssertEqual(lines["remarks"]?.arrayValue?.first?["replies"], .int(1))
        XCTAssertNil(lines["remarks"]?.arrayValue?.first?["thread"])
        XCTAssertEqual(try GhidraTools.ticketsAnswer(full, module: true, verbose: true, arguments: AgentArguments([:])), full)
    }

    /// The board's list is a row per ticket — no remarks — paged by `limit`
    /// and `after`; `verbose` pages the tickets whole.
    func testTheBoardListsATicketPerRowInPages() async throws {
        let book = try TicketBook(database: testDatabase(in: folder))
        var modules: [String] = []
        for index in 0..<5 {
            let module = String(repeating: String(index), count: 64)
            modules.append(module)
            _ = try await book.add(.init(severity: .wrong, text: String(repeating: "long ", count: 400)), module: module,
                                   name: "M\(index)", reviewer: reviewer.author, by: verifier)
        }
        let listed = try JSONValue.parse(TicketBook.encoder.encode(await book.list().map(TicketBook.Listed.init)))
        var seen: [String] = []
        var after: String?
        repeat {
            var values: [String: JSONValue] = ["limit": 2]
            if let after { values["after"] = .string(after) }
            let page = try GhidraTools.ticketsAnswer(listed, module: false, verbose: false, arguments: AgentArguments(values))
            XCTAssertEqual(page["total"], .int(5))
            let rows = try XCTUnwrap(page["tickets"]?.arrayValue)
            XCTAssertLessThanOrEqual(rows.count, 2)
            for row in rows {
                XCTAssertEqual(row["remarks"], .int(1))
                XCTAssertEqual(row["open_remarks"], .int(1))
                XCTAssertEqual(row["state"]?.stringValue, "open")
                XCTAssertFalse(String(decoding: row.encoded(), as: UTF8.self).contains("long long"))
                seen.append(try XCTUnwrap(row["module"]?.stringValue))
            }
            after = page["next"]?.stringValue
        } while after != nil
        XCTAssertEqual(Set(seen), Set(modules))
        XCTAssertEqual(seen.count, 5)

        let whole = try GhidraTools.ticketsAnswer(listed, module: false, verbose: true, arguments: AgentArguments([:]))
        XCTAssertEqual(whole["tickets"]?.arrayValue?.first?["remarks"]?.arrayValue?.count, 1)
        // A cursor from another question is refused.
        let first = try GhidraTools.ticketsAnswer(listed, module: false, verbose: false, arguments: AgentArguments(["limit": 2]))
        XCTAssertThrowsError(try GhidraTools.ticketsAnswer(listed, module: false, verbose: false, arguments: AgentArguments(
            ["after": try XCTUnwrap(first["next"]), "state": "closed"])))
    }

    private func assertRefused(_ status: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
                               _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("taken: \(message)", file: file, line: line)
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, status, "\(message): \(error)", file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }
}
