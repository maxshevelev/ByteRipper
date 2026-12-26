import Foundation
import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS §16.1 L2: what one proposal of taken types may carry — new C,
/// new descriptions of several types, or both — and when an agreed one no
/// longer fits the archive.
final class TakenChangeTests: XCTestCase {
    private typealias Held = GhidraHost.SharedDefinition
    private let there: [String: GhidraHost.SharedDefinition] = [
        "ONE": .init(c: "one", description: "Old one.", describedOn: "_ONE"), "TWO": .init(c: "two", describedOn: "_TWO"),
        "_ONE": .init(c: "tag one", description: "Old one.", describedOn: "_ONE"),
        "ALIAS": .init(c: "typedef ONE ALIAS", description: "Old one."),
        "SAME": .init(c: "typedef struct _ONE SAME", describedOn: "_ONE"),
        "OLD": .init(c: "old", revision: "edk2-stable202011"), "FAR": .init(c: "far", inProgram: false),
        "KEPT_OUT": .init(c: "out", inProgram: false, describedOn: "_KEPT_OUT", otherBoard: true)
    ]

    private func change(_ texts: [String: String]? = nil, one: String? = nil,
                        say given: [String: String] = [:]) throws -> GhidraHost.TakenChange {
        try GhidraHost.takenChange(texts: texts ?? [:], hasC: texts != nil, description: one, descriptions: given, there: there)
    }

    /// The type an agreed proposal is closed over as changed since.
    private func changed(_ proposal: TypeProposalBook.Proposal, _ there: [String: GhidraHost.SharedDefinition]) -> String? {
        var facts = GhidraHost.fateFacts(proposal)
        facts.whole = true
        guard case .changedSince(let name) = ProposalFate.decide(facts, .init(
            archive: there.mapValues(\.c), descriptions: there.mapValues(\.description))) else { return nil }
        return name
    }

    private func refused(_ words: String, status: Int = 409, line: UInt = #line,
                         _ body: () throws -> GhidraHost.TakenChange) {
        XCTAssertThrowsError(try body(), line: line) { error in
            XCTAssertEqual((error as? GhidraHostError)?.status, status, "\(error)", line: line)
            XCTAssertTrue("\(error)".contains(words), "\(error)", line: line)
        }
    }

    func testDescriptionsAloneKeepTheArchivesC() throws {
        let made = try change(say: ["ONE": "What one is.", "TWO": "What two is."])
        XCTAssertEqual(made.describedOnly, ["ONE", "TWO"])
        XCTAssertEqual(made.moduleC, ["ONE": "one", "TWO": "two"])
        XCTAssertEqual(made.sharedC, made.moduleC)
        XCTAssertEqual(made.sharedDescriptions, ["ONE": "Old one.", "TWO": ""])
        XCTAssertEqual(made.proposedText(of: "ONE"), "What one is.", "the archive's own C is not what is proposed")
    }

    func testOneTypeChangesItsCAndAnotherItsDescription() throws {
        let made = try change(["ONE": "one more"], say: ["ONE": "What one is.", "TWO": "What two is."])
        XCTAssertEqual(made.describedOnly, ["TWO"])
        XCTAssertEqual(made.moduleC["ONE"], "one more")
        XCTAssertEqual(made.proposedText(of: "ONE"), "one more\nWhat one is.")
    }

    func testOneTextIsTheOneTypesOfTheC() throws {
        let made = try change(["ONE": "one more", "_ONE": "tag one"], one: "What one is.")
        XCTAssertEqual(made.descriptions, ["ONE": "What one is."])
        refused("one `description` is for the one type", status: 400) { try change(["ONE": "x", "TWO": "y"], one: "Both.") }
        refused("one `description` is for the one type", status: 400) { try change(one: "Which?") }
    }

    /// §16.1 L7: what a take refuses is put right by a proposal, so the module need not know it.
    func testATypeATakeRefusedForAnotherBoardIsProposed() throws {
        XCTAssertEqual(try change(say: ["KEPT_OUT": "The chip's."]).describedOnly, ["KEPT_OUT"])
        XCTAssertEqual(try change(["KEPT_OUT": "plain"]).moduleC, ["KEPT_OUT": "plain"])
    }

    private func filing(_ c: String, over archive: String) throws -> GhidraHost.TakenChange {
        try GhidraHost.takenChange(texts: ["T": c], hasC: true, description: nil, descriptions: [:],
                                   there: ["T": .init(c: archive, description: "What T is.", describedOn: "T")])
    }

    func testAnEnumMemberLeftOutIsRefusedByName() throws {
        let two = "enum T {\n    A = 0x1, // first\n    B = 0x2\n}"
        refused("T: B") { try self.filing("enum T {\n    A = 0x2\n}", over: two) }
        let made = try filing("enum T {\n    A = 0x1,\n    C = 0x2\n}", over: two)
        XCTAssertEqual(made.moduleC["T"], "enum T {\n    A = 0x1, // first\n    C = 0x2\n}", "renamed, the comment kept")
        XCTAssertEqual(made.kept, ["T": ["A", "description"]])
        refused("nothing to propose") { try self.filing("enum T {\n    A = 0x1,\n    B = 0x2\n}", over: two) }
    }

    func testAFieldDroppedIsNamedForTheVoters() throws {
        let made = try filing("struct T {\n    /* 0x00 */ UINT32 A;\n    /* 0x04 */ UINT8 Unknown04[4];\n}",
                              over: "struct T {\n    /* 0x00 */ UINT32 A;\n    /* 0x04 */ UINT32 B;\n}")
        XCTAssertEqual(made.fieldsGone, ["T": ["B"]])
    }

    func testWhatIsRefused() {
        refused("is empty", status: 400) { try change(say: ["ONE": " "]) }
        refused("are one type", status: 400) { try change(say: ["ONE": "A.", "_ONE": "A."]) }
        refused("no description of its own") { try change(say: ["ALIAS": "A."]) }
        refused("ONE and SAME are one type", status: 400) { try change(say: ["ONE": "A.", "SAME": "B."]) }
        refused("hold no NONE") { try change(say: ["NONE": "A."]) }
        refused("neither holds FAR") { try change(say: ["FAR": "A."]) }
        refused("at the revision") { try change(say: ["OLD": "A."]) }
        refused("nothing to propose") { try change(say: ["ONE": "Old one."]) }
        refused("defines no type", status: 400) { try change([:], say: [:]) }
    }

    func testTooLongDescriptionsAreRefusedNotCut() throws {
        let most = String(repeating: "x", count: TicketBook.textLimit)
        XCTAssertEqual(try change(say: ["TWO": most]).descriptions["TWO"], most)
        refused("description of TWO is longer than", status: 400) { try change(say: ["TWO": most + "x"]) }
        let many = Dictionary(uniqueKeysWithValues: (0..<9).map { ("T\($0)", most) })
        let held = many.mapValues { _ in Held(c: "c", describedOn: nil) }
        XCTAssertThrowsError(try GhidraHost.takenChange(texts: [:], hasC: false, description: nil, descriptions: many, there: held)) {
            XCTAssertTrue("\($0)".contains("together are longer than"), "\($0)")
        }
    }

    func testWhatTheArchiveHasAlreadyIsPassedOver() throws {
        let made = try change(say: ["ONE": "Old one.", "TWO": "What two is."])
        XCTAssertEqual(made.moduleC.keys.sorted(), ["TWO"])
    }

    func testAProposalTheMergeTookInPartIsHeldBackWhole() {
        func proposal(_ id: String, _ names: [String], only: [String] = []) -> TypeProposalBook.Proposal {
            var made = TypeProposalBook.Proposal(
                id: id, at: Date(timeIntervalSince1970: 0), module: "m", name: nil, bits: "Nds32", names: names, moduleC: [:], sharedC: [:], origins: [:],
                entries: nil, change: nil, author: "A", holder: "h", reason: "", votes: [], state: .agreed, decided: nil, applied: nil)
            made.describedOnly = only
            return made
        }
        let two = proposal("aa", ["A", "B", "C"], only: ["C"]), other = proposal("bb", ["D"])
        let out = GhidraHost.heldBack([two, other], replacements: ["_B", "C", "E"])
        XCTAssertEqual(out.map(\.proposal.id), ["aa"], "A went in and B did not: neither goes")
        XCTAssertEqual(out.first?.names, ["B"], "a type only described is not what holds it back")
        XCTAssertTrue(GhidraHost.heldBack([two], replacements: ["C", "E"]).isEmpty)
    }

    func testANewerDescriptionOfATypeWhoseCChangesIsNotOverwritten() throws {
        let made = try change(["ONE": "one more"], say: ["ONE": "What one is."])
        var proposal = TypeProposalBook.Proposal(
            id: "aa", at: Date(timeIntervalSince1970: 0), module: "m", name: nil, bits: "X64", names: ["ONE"], moduleC: made.moduleC, sharedC: made.sharedC,
            origins: [:], entries: nil, change: nil, author: "A", holder: "h", reason: "", votes: [], state: .agreed,
            decided: nil, applied: nil)
        proposal.descriptions = made.descriptions
        proposal.sharedDescriptions = made.sharedDescriptions
        XCTAssertNil(changed(proposal, there))
        var now = there
        now["ONE"]?.description = "Another's words."
        XCTAssertEqual(changed(proposal, now), "ONE")
        XCTAssertTrue(GhidraHost.filedDescriptions(proposal).isEmpty, "it goes with its C")
        var early = proposal
        early.sharedDescriptions = nil
        XCTAssertNil(changed(early, now), "filed before the old text was kept: not closed for that")
        proposal.describedOnly = ["ONE"]
        XCTAssertEqual(GhidraHost.filedDescriptions(proposal)["ONE"], ["text": "What one is.", "was": "Old one."])
    }

    func testACommentWrittenSinceStaysUnlessTheProposalChangedItToo() {
        func text(_ size: String, _ run: String, _ extra: String = "") -> String {
            "typedef struct _P {\n    /* 0x00 */ UINT32 Size[2];\(size)\n\(extra)    /* 0x08 */ int (*Run)(int A);\(run)\n} P;"
        }
        let filed = text(" // bytes", ""), grown = "    /* 0x04 */ UINT8 Low : 3; // new\n"
        func kept(_ proposed: String, _ now: String) -> String? {
            GhidraHost.keepingNewerComments(filed: filed, proposed: proposed, now: now)
        }
        XCTAssertEqual(kept(text(" // bytes", "", grown), text(" // the whole size, see https://x", " // starts it")),
                       text(" // the whole size, see https://x", " // starts it", grown), "both newer ones stay")
        XCTAssertEqual(kept(text(" // in bytes", "", grown), filed), text(" // in bytes", "", grown), "its own change goes in")
        XCTAssertEqual(kept(text(" // bytes", "", grown), text("", "")), text("", "", grown), "one taken away stays away")
        XCTAssertNil(kept(text(" // in bytes", ""), text(" // in words", "")), "both changed one comment")
        XCTAssertEqual(GhidraHost.lostComment(filed: filed, proposed: text(" // in bytes", ""), now: text(" // in words", "")), "Size")
        XCTAssertEqual(kept(text(" // in bytes", ""), text(" // in bytes", "")), text(" // in bytes", ""), "the same change")
        XCTAssertNil(kept("typedef struct _P {\n    UINT32 Length; // bytes\n} P;", text(" // in words", "")), "its member is gone")
        XCTAssertEqual(GhidraHost.keepingNewerComments(
            filed: "enum E {\n    One = 0x1,\n    Two = 0x2\n}", proposed: "enum E {\n    One = 0x1,\n    Two = 0x2,\n    Six = 0x6\n}",
            now: "enum E {\n    One = 0x1, // first\n    Two = 0x2\n}"),
            "enum E {\n    One = 0x1, // first\n    Two = 0x2,\n    Six = 0x6\n}")
    }

    func testATypeWhoseCChangesKeepsTheArchivesDescriptionOfToday() {
        func restored(_ descriptions: [String: String]) -> [String: String] {
            var made = TypeProposalBook.Proposal(
                id: "aa", at: Date(timeIntervalSince1970: 0), module: "m", name: nil, bits: "X64", names: ["ONE", "_ONE", "ALIAS"],
                moduleC: [:], sharedC: [:], origins: [:], entries: nil, change: nil, author: "A", holder: "h", reason: "",
                votes: [], state: .agreed, decided: nil, applied: nil)
            made.descriptions = descriptions
            return GhidraHost.descriptionsToRestore(made, there: there)
        }
        XCTAssertEqual(restored([:]), ["ONE": "Old one.", "_ONE": "Old one."], "not the module's older one; none for an alias")
        XCTAssertEqual(restored(["ONE": "New."]), ["ONE": "New.", "_ONE": "New."], "one type, one description")
    }

    func testAnAgreedProposalMovesWithTheArchive() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TakenChangeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = try TypeProposalBook(database: testDatabase(in: folder))
        let made = try change(["ONE": "one more"], say: ["TWO": "What two is."])
        let module = String(repeating: "ab", count: 32)
        var draft = TypeProposalBook.Draft(module: module, name: "M", bits: "X64", names: made.moduleC.keys.sorted(),
                                           moduleC: made.moduleC, sharedC: made.sharedC, origins: [:])
        draft.taken = true
        draft.descriptions = made.descriptions
        draft.sharedDescriptions = made.sharedDescriptions
        draft.describedOnly = made.describedOnly
        let filed = try await book.propose(draft, reason: "why", by: .init(author: "A", holder: "h"))
        // As a reader and as the next start of the server have it.
        let again = try TypeProposalBook(database: testDatabase(in: folder))
        let kept = await again.proposal(filed.id)
        let proposal = try XCTUnwrap(kept)
        XCTAssertEqual(proposal.describedOnly, ["TWO"])
        let shown = try XCTUnwrap(JSONSerialization.jsonObject(with: TicketBook.encoder.encode(
            TypeProposalBook.Summary(proposal, withTypes: true))) as? [String: Any])
        XCTAssertEqual(shown["descriptions"] as? [String: String], ["TWO": "What two is."])
        XCTAssertEqual(shown["shared_descriptions"] as? [String: String], ["TWO": ""])

        XCTAssertNil(changed(proposal, there))
        var now = there
        now["TWO"]?.description = "Another's words."
        XCTAssertEqual(changed(proposal, now), "TWO", "a newer description is not overwritten")
        now["TWO"]?.description = "What two is."
        XCTAssertNil(changed(proposal, now), "the archive has it already: a stopped publish goes on")

        // The module takes back only what the proposal changed in it.
        _ = try await again.force(filed.id, agree: true, note: nil, by: "person")
        try await again.markApplied([filed.id], revision: 1, version: 2)
        let retaken = await again.appliedTaken(module: module)
        XCTAssertEqual(retaken, ["ONE"])
    }
}
