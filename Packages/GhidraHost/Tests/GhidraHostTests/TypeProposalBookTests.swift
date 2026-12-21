import Foundation
import XCTest
@testable import GhidraHost

/// Agents agreeing a replacement of shared types: two agents other than the
/// author agree and none objects; an objection holds it until its author
/// votes again; one live proposal per module and per type; the author
/// withdraws; an administrator decides whatever the votes.
final class TypeProposalBookTests: XCTestCase {
    private var folder: URL!
    private let module = String(repeating: "ab", count: 32)
    private let other = String(repeating: "cd", count: 32)
    private let author = TicketBook.Caller(author: "Reviewer · bench-mac", holder: "token bench-mac")
    private let first = TicketBook.Caller(author: "Verifier · bench-mac", holder: "token bench-mac")
    private let second = TicketBook.Caller(author: "Review Manager", holder: "local MCP")

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TypeProposalBookTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func draft(_ module: String, _ names: [String] = ["CUT_PPI", "_CUT_PPI"]) -> TypeProposalBook.Draft {
        .init(module: module, name: "Module", bits: "Ia32", names: names,
              moduleC: Dictionary(uniqueKeysWithValues: names.map { ($0, "ours \($0)") }),
              sharedC: Dictionary(uniqueKeysWithValues: names.map { ($0, "theirs \($0)") }), origins: [:])
    }

    private func refused(_ body: () async throws -> Void, _ words: String, status: Int = 409,
                         file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("not refused", file: file, line: line)
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, status, "\(error)", file: file, line: line)
            XCTAssertTrue("\(error)".contains(words), "\(error)", file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }

    func testTwoOtherAgentsAgreeingWithNoObjectionAgreeIt() async throws {
        let book = try TypeProposalBook(database: testDatabase(in: folder))
        let proposal = try await book.propose(draft(module), reason: "Function1C is read at +0x20", by: author)
        XCTAssertEqual(proposal.state, .open)
        await refused({ _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: self.author) }, "other agents vote")
        var now = try await book.vote(proposal.id, choice: .agree, text: nil, by: first)
        XCTAssertEqual(now.state, .open, "one is not enough")
        // The same agent again, by another spelling, is still one agent.
        now = try await book.vote(proposal.id, choice: .agree, text: "again",
                                  by: .init(author: "verifier · BENCH-MAC", holder: "local MCP"))
        XCTAssertEqual(now.agrees.count, 1)
        XCTAssertEqual(now.state, .open)
        now = try await book.vote(proposal.id, choice: .agree, text: nil, by: second)
        XCTAssertEqual(now.state, .agreed)
        let agreed = await book.agreed(module: module.uppercased())
        XCTAssertEqual(agreed.map(\.id), [proposal.id])
        // It outlives the book.
        let again = try TypeProposalBook(database: testDatabase(in: folder))
        let read = await again.proposal(proposal.id)
        XCTAssertEqual(read?.state, .agreed)
        try await again.markApplied([proposal.id], revision: 7, version: 3)
        let applied = await again.proposal(proposal.id)
        XCTAssertEqual(applied?.state, .applied)
        XCTAssertEqual(applied?.applied?.version, 3)
    }

    func testAnObjectionHoldsItUntilItsAuthorVotesAgain() async throws {
        let book = try TypeProposalBook(database: testDatabase(in: folder))
        let proposal = try await book.propose(draft(module), reason: "the layout the code reads", by: author)
        _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: first)
        await refused({ _ = try await book.vote(proposal.id, choice: .object, text: " ", by: self.second) }, "say why",
                      status: 400)
        var now = try await book.vote(proposal.id, choice: .object, text: "PlatformStage1Pei reads +0x1C as Function1C",
                                      by: second)
        XCTAssertEqual(now.objections, ["Review Manager"])
        now = try await book.vote(proposal.id, choice: .agree, text: nil,
                                  by: .init(author: "Analyzis", holder: "local MCP"))
        XCTAssertEqual(now.state, .open, "two agree, one objects")
        now = try await book.vote(proposal.id, choice: .agree, text: "checked again: it is +0x20", by: second)
        XCTAssertEqual(now.state, .agreed)
        // An objection after the agreement takes it back before it is applied.
        now = try await book.vote(proposal.id, choice: .object, text: "no, after all", by: first)
        XCTAssertEqual(now.state, .open)
    }

    func testOneLiveProposalPerModuleAndPerTypeAndOnlyTheAuthorWithdraws() async throws {
        let book = try TypeProposalBook(database: testDatabase(in: folder))
        await refused({ _ = try await book.propose(self.draft(self.module), reason: "", by: self.author) }, "say why",
                      status: 400)
        await refused({ _ = try await book.propose(self.draft(self.module, []), reason: "x", by: self.author) },
                      "nothing to propose")
        let proposal = try await book.propose(draft(module), reason: "evidence", by: author)
        await refused({ _ = try await book.propose(self.draft(self.module, ["OTHER"]), reason: "x", by: self.author) },
                      proposal.id)
        await refused({ _ = try await book.propose(self.draft(self.other), reason: "x", by: self.first) }, "CUT_PPI")
        await refused({ _ = try await book.withdraw(proposal.id, note: nil, by: self.first) }, "only its author")
        let withdrawn = try await book.withdraw(proposal.id, note: "the shared one is right", by: author)
        XCTAssertEqual(withdrawn.state, .withdrawn)
        await refused({ _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: self.first) }, "withdrawn")
        // The way is free again.
        let next = try await book.propose(draft(other), reason: "evidence", by: first)
        XCTAssertEqual(next.state, .open)
    }

    func testAnAdministratorDecidesWhateverTheVotes() async throws {
        let book = try TypeProposalBook(database: testDatabase(in: folder))
        let proposal = try await book.propose(draft(module), reason: "evidence", by: author)
        let agreed = try await book.force(proposal.id, agree: true, note: "read it myself", by: "admin")
        XCTAssertEqual(agreed.state, .agreed)
        XCTAssertEqual(agreed.decided?.forced, true)
        let other = try await book.propose(draft(self.other, ["X"]), reason: "evidence", by: first)
        let rejected = try await book.force(other.id, agree: false, note: nil, by: "admin")
        XCTAssertEqual(rejected.state, .rejected)
        await refused({ _ = try await book.force(other.id, agree: true, note: nil, by: "admin") }, "rejected already")
    }

    /// An agreement is about the layout: a field comment written since the
    /// vote leaves it standing, a changed field does not (issue 0e3e55f8).
    func testAnAgreementIgnoresCommentsWrittenSinceTheVote() {
        let voted = "typedef struct _P {\n    /* 0x00 */ UINT32 Unknown0;\n    /* 0x04 */ P_Read * Read;\n} /* size 0x8 */ P;"
        let commented = "typedef struct _P {\n    /* 0x00 */ UINT32 Unknown0;\n    // the read slot\n"
            + "    /* 0x04 */ P_Read * Read; // Read(This, Address, &Value). Proposal d8deb388.\n} /* size 0x8 */ P;"
        let changed = voted.replacingOccurrences(of: "P_Read * Read", with: "UINT32 Unknown4")
        XCTAssertTrue(GhidraHost.sameLayout(commented, voted))
        XCTAssertFalse(GhidraHost.sameLayout(changed, voted))
        XCTAssertTrue(GhidraHost.sameLayout(nil, nil))
        XCTAssertFalse(GhidraHost.sameLayout(voted, nil))
    }

    /// TOOL_CONTRACTS §16.1 L5: a migration proposal keeps a module's own
    /// version, tagged with where it came from. It waits for a reviewer: the
    /// one-live rules neither stop it nor are stopped by it, a name a live
    /// one keeps is not filed again, and only agreed ones are restored.
    func testAMigrationProposalKeepsTheModulesVersionAndWaitsForAReviewer() async throws {
        let book = try TypeProposalBook(database: testDatabase(in: folder))
        let agents = try await book.propose(draft(module), reason: "the archive's is short", by: author)
        let kept = try await book.fileMigration(draft(module, ["CUT_PPI", "_CUT_PPI", "OTHER_T"]), revision: 7)
        let migration = try XCTUnwrap(kept, "an agent's proposal for the same names does not stop it")
        XCTAssertEqual(migration.migration?.revision, 7)
        XCTAssertTrue(migration.reason.hasPrefix("L5 migration, the version Module held at revision 7"), migration.reason)
        XCTAssertEqual(migration.state, .open)
        XCTAssertEqual(migration.author, "byteripper-server")
        let again = try await book.fileMigration(draft(module, ["CUT_PPI", "OTHER_T"]), revision: 8)
        XCTAssertNil(again, "what a live migration proposal keeps is not filed twice")
        let keeping = await book.migrationKeeping("OTHER_T", module: module, text: "ours OTHER_T")
        XCTAssertEqual(keeping, migration.id, "the answer still names the proposal that keeps it")
        let edited = TypeProposalBook.Draft(module: module, name: "Module", bits: "Ia32", names: ["OTHER_T"],
                                            moduleC: ["OTHER_T": "ours OTHER_T, edited since"],
                                            sharedC: ["OTHER_T": "theirs OTHER_T"], origins: [:])
        let refiled = try await book.fileMigration(edited, revision: 8)
        XCTAssertEqual(refiled?.names, ["OTHER_T"], "an edit made since is kept in a proposal of its own")
        XCTAssertEqual(refiled?.moduleC["OTHER_T"], "ours OTHER_T, edited since")
        let more = try await book.fileMigration(draft(other, ["CUT_PPI"]), revision: nil)
        XCTAssertNotNil(more, "another module's own version of the same name is kept too")
        _ = try await book.withdraw(agents.id, note: nil, by: author)
        _ = try await book.propose(draft(module, ["NEW_T"]), reason: "another", by: author)
        let none = await book.agreedMigrations(module: module)
        XCTAssertTrue(none.isEmpty, "nothing is restored before a reviewer agrees")
        _ = try await book.vote(migration.id, choice: .agree, text: nil, by: first)
        _ = try await book.vote(migration.id, choice: .agree, text: nil, by: second)
        let agreed = await book.agreedMigrations(module: module)
        XCTAssertEqual(agreed.map(\.id), [migration.id])
        XCTAssertEqual(agreed.first?.moduleC["OTHER_T"], "ours OTHER_T")
    }

    /// TOOL_CONTRACTS §16.1 L2: a change of taken types, written as C, is
    /// voted like any proposal and, agreed, made the module's own at its next
    /// publish, as an agreed migration is; it survives a reload.
    func testAChangeOfTakenTypesIsMadeTheModulesOwnOnceAgreed() async throws {
        let database = try testDatabase(in: folder)
        let book = try TypeProposalBook(database: database)
        var change = draft(module, ["PEI_CORE_INSTANCE"])
        change.taken = true
        let proposal = try await book.propose(change, reason: "EDK2's field names, every offset the same", by: author)
        XCTAssertEqual(proposal.taken, true)
        let before = await book.agreedMigrations(module: module)
        XCTAssertTrue(before.isEmpty, "nothing is made the module's own before two agree")
        _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: first)
        _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: second)
        let reloaded = try TypeProposalBook(database: database)
        let agreed = await reloaded.agreedMigrations(module: module)
        XCTAssertEqual(agreed.map(\.id), [proposal.id])
        XCTAssertEqual(agreed.first?.moduleC["PEI_CORE_INSTANCE"], "ours PEI_CORE_INSTANCE")
        let none = await reloaded.appliedTaken(module: module)
        XCTAssertTrue(none.isEmpty, "nothing is taken again before the change is applied")
        try await reloaded.markApplied([proposal.id], revision: 4, version: 9)
        let retake = await reloaded.appliedTaken(module: module)
        XCTAssertEqual(retake, ["PEI_CORE_INSTANCE"], "an applied change's types are taken again at the next publish")
    }

    /// TOOL_CONTRACTS §16.1 L5: an applied migration's types are held again,
    /// as an applied change of a taken type's are.
    func testAnAppliedMigrationsTypesAreTakenAgain() async throws {
        let database = try testDatabase(in: folder)
        let book = try TypeProposalBook(database: database)
        let filed = try await book.fileMigration(draft(module, ["PEI_CORE_INSTANCE"]), revision: 3)
        let proposal = try XCTUnwrap(filed)
        _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: first)
        _ = try await book.vote(proposal.id, choice: .agree, text: nil, by: second)
        let before = await book.appliedTaken(module: module)
        XCTAssertTrue(before.isEmpty, "nothing is taken again before the migration is applied")
        try await book.markApplied([proposal.id], revision: 4, version: 9)
        let retake = await book.appliedTaken(module: module)
        XCTAssertEqual(retake, ["PEI_CORE_INSTANCE"])
    }

    /// Issue 070f6c79: a proposal that lists a typedef covers the tag its C
    /// is written over, and nothing else of that name.
    func testATypedefCoversOnlyTheTagItsCIsWrittenOver() {
        XCTAssertTrue(GhidraHost.isTagOfTypedef("_PEI_CORE_INSTANCE",
            typedefC: "typedef struct _PEI_CORE_INSTANCE {\n    /* 0x00 */ UINTN Signature;\n} PEI_CORE_INSTANCE;"))
        XCTAssertTrue(GhidraHost.isTagOfTypedef("_KIND", typedefC: "typedef enum _KIND{ KindA = 0 } KIND;"))
        XCTAssertTrue(GhidraHost.isTagOfTypedef("_U", typedefC: "typedef union _U { int A; } U;"))
        XCTAssertFalse(GhidraHost.isTagOfTypedef("_X", typedefC: "typedef _X * X;"), "a pointer typedef")
        XCTAssertFalse(GhidraHost.isTagOfTypedef("_X", typedefC: "typedef struct _X * X;"), "a pointer to the tag")
        XCTAssertFalse(GhidraHost.isTagOfTypedef("_X", typedefC: "typedef struct _Y { int A; } X;"), "another tag")
        XCTAssertFalse(GhidraHost.isTagOfTypedef("_X", typedefC: "typedef UINT32 X;"), "a scalar")
        XCTAssertFalse(GhidraHost.isTagOfTypedef("X", typedefC: "typedef struct X { int A; } X;"), "not a tag name")
        XCTAssertFalse(GhidraHost.isTagOfTypedef("_X", typedefC: nil))
    }
}
