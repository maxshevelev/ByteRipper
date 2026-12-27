import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS §16.1 L2, "What becomes of an agreed proposal", lines 1 to 3
/// and their order, over the texts alone: nothing of Ghidra's is asked.
final class ProposalFateTests: XCTestCase {
    private func type(_ size: String = "UINT32", _ first: String = "", _ second: String = "", name: String = "S") -> String {
        "typedef struct _\(name) {\n    /* 0x00 */ \(size) Size;\(first)\n    /* 0x04 */ UINT32 Next;\(second)\n} /* size 0x8 */ \(name);"
    }
    private func values(_ members: String...) -> String { "enum S {\n    " + members.joined(separator: "\n    ") + "\n}" }

    private func agreed(_ proposed: String, read: String, whole: Bool = true) -> ProposalFate.Agreed {
        .init(names: ["S"], proposed: ["S": proposed], read: ["S": read], whole: whole)
    }
    private func fate(_ agreed: ProposalFate.Agreed, _ archive: String, program: String = "") -> ProposalFate {
        ProposalFate.decide(agreed, .init(archive: ["S": archive], program: ["S": program]))
    }

    func testTheThreeTextsOfTheArchive() {
        let change = agreed(type("INT32"), read: type())
        XCTAssertEqual(fate(change, type()), .live, "as the voters read it")
        XCTAssertEqual(fate(change, type("INT32")), .heldAlready)
        XCTAssertEqual(fate(change, type("UINT16")), .changedSince("S"))
        XCTAssertEqual(ProposalFate.decide(change, .init(archive: [:])), .changedSince("S"), "taken out of the archive")
    }

    func testACommentAloneIsAChange() {
        let change = agreed(type("UINT32", " // bytes"), read: type())
        XCTAssertEqual(fate(change, type()), .live)
        XCTAssertEqual(fate(change, type("UINT32", " // bytes")), .heldAlready)
        XCTAssertEqual(fate(change, type("UINT32", " // words")), .changedSince("S"), "both changed that comment")
    }

    func testACommentWrittenSinceIsNoDifference() {
        let change = agreed(type("INT32"), read: type())
        XCTAssertEqual(fate(change, type("INT32", "", " // the next one")), .heldAlready)
        XCTAssertEqual(fate(change, type("UINT32", "", " // the next one")), .live)
    }

    func testACommentLeftOutStaysAndItsCorrectionClosesNothing() {
        let change = agreed(type("INT32"), read: type("UINT32", "", " // next"))
        XCTAssertEqual(fate(change, type("UINT32", "", " // the next one")), .live)
        XCTAssertEqual(fate(change, type("INT32", "", " // next")), .heldAlready)
        XCTAssertEqual(fate(change, type("INT32", "", " // the next one")), .heldAlready)
    }

    func testOneOfTwoTypesHeldAlreadyGoesOn() {
        let two = ProposalFate.Agreed(names: ["S", "T"], proposed: ["S": type("INT32"), "T": type("INT32", name: "T")],
                                      read: ["S": type(), "T": type(name: "T")], whole: true)
        func at(_ one: String, _ other: String) -> ProposalFate {
            ProposalFate.decide(two, .init(archive: ["S": type(one), "T": type(other, name: "T")]))
        }
        XCTAssertEqual(at("INT32", "UINT32"), .live)
        XCTAssertEqual(at("INT32", "INT32"), .heldAlready)
        XCTAssertEqual(at("INT32", "UINT16"), .changedSince("T"))
    }

    func testADescriptionCounts() {
        var change = ProposalFate.Agreed(names: ["S"], proposed: ["S": type()], read: ["S": type()], whole: true)
        change.descriptions = ["S": "New."]
        change.readDescriptions = ["S": "Old."]
        change.describedOnly = ["S"]
        func at(_ words: String, _ c: String? = nil) -> ProposalFate {
            ProposalFate.decide(change, .init(archive: ["S": c ?? type()], descriptions: ["S": words]))
        }
        XCTAssertEqual(at("Old."), .live)
        XCTAssertEqual(at("New."), .heldAlready)
        XCTAssertEqual(at("Another's."), .changedSince("S"))
        XCTAssertEqual(at("Old.", type("UINT32", " // bytes")), .changedSince("S"), "a comment counts for a description alone")
        change.readDescriptions = nil
        XCTAssertEqual(at("Another's."), .live, "filed before the archive's was kept")
    }

    func testAModulesOwnTypeIsToldByItsLayout() {
        let own = agreed(type("INT32", " // bytes"), read: type(), whole: false)
        XCTAssertEqual(fate(own, type(), program: type("INT32")), .live, "the module's comment deleted since")
        XCTAssertEqual(fate(own, type(), program: type("INT32", " // bytes", " // more")), .live, "one added since")
        XCTAssertEqual(fate(own, type(), program: type()), .noLongerOffered("S"), "it took the archive's version")
        XCTAssertEqual(fate(own, type("INT32"), program: type("UINT16")), .heldAlready, "before what the module edited on")
        XCTAssertEqual(fate(own, type("UINT16"), program: type("UINT16")), .changedSince("S"), "before no longer offered")
    }

    func testAMigrationsModuleHoldsTheArchivesVersion() {
        var kept = agreed(type("INT32"), read: type())
        kept.migration = true
        XCTAssertEqual(fate(kept, type(), program: type()), .live)
        XCTAssertEqual(fate(kept, type("INT32"), program: type()), .heldAlready)
    }

    func testAnEnumsOtherMembersAreNoDifference() {
        let whole = agreed(values("A = 0x1"), read: values("A = 0x1,", "B = 0x2"))
        XCTAssertEqual(fate(whole, values("A = 0x1,", "B = 0x2")), .heldAlready, "a migration with a member fewer has nothing to put in")
        let own = agreed(values("A = 0x5"), read: values("A = 0x1,", "B = 0x2"), whole: false)
        XCTAssertEqual(fate(own, values("A = 0x5,", "B = 0x2"), program: values("A = 0x5")), .heldAlready)
        XCTAssertEqual(fate(own, values("A = 0x1,", "B = 0x2,", "C = 0x3"), program: values("A = 0x5")), .live, "another module added one")
    }

    func testAnEntryIsSettledWithTheTypes() {
        let field = ProposalFate.Field(field: "comment", held: "old", offered: "new")
        var change = agreed(type("INT32"), read: type(), whole: false)
        change.entries = ["e1": [field]]
        func at(_ archive: String, _ held: String, offered: [ProposalFate.Field]?) -> ProposalFate {
            ProposalFate.decide(change, .init(archive: ["S": archive], program: ["S": type("INT32")],
                                              registry: ["e1": ["comment": held]], offered: offered.map { ["e1": $0] } ?? [:]))
        }
        XCTAssertEqual(at(type("INT32"), "new", offered: nil), .heldAlready)
        XCTAssertEqual(at(type("INT32"), "old", offered: [field]), .live, "the types are there, the entry is not")
        XCTAssertEqual(at(type(), "new", offered: nil), .live, "the entry is there, the types are not")
        XCTAssertEqual(at(type(), "third", offered: [field]), .changedSince("e1"))
        XCTAssertEqual(at(type(), "old", offered: nil), .noLongerOffered("e1"))
        XCTAssertEqual(at(type(), "old", offered: [.init(field: "comment", held: "old", offered: "other")]), .noLongerOffered("e1"))
    }

    /// TOOL_CONTRACTS §16.1, line 3: a reason the voters were not shown.
    func testAReasonGivenSinceTheVoteClosesTheProposalAndIsNamed() {
        let plate = ProposalFate.Field(field: "plate", held: "old", offered: "new")
        let reason = ProposalFate.Field(field: "signature_reason", held: "", offered: "SetMem.c:42")
        var change = ProposalFate.Agreed(names: [], proposed: [:], read: [:], whole: false)
        change.entries = ["e1": [plate]]
        XCTAssertEqual(ProposalFate.decide(change, .init(archive: [:], registry: ["e1": ["plate": "old"]], offered: ["e1": [plate, reason]])),
                       .noLongerOffered("e1"))
        XCTAssertEqual(ProposalFate.differing([plate], [plate, reason]), ["signature_reason"])
        XCTAssertEqual(ProposalFate.differing([plate], [plate]), [])
    }

    func testAFieldTheRegistryTookMeanwhileIsNoLongerNeededInTheOffer() {
        let comment = ProposalFate.Field(field: "comment", held: "old", offered: "new")
        let name = ProposalFate.Field(field: "name", held: "A", offered: "B")
        var change = ProposalFate.Agreed(names: [], proposed: [:], read: [:], whole: false)
        change.entries = ["e1": [comment, name]]
        func at(_ offered: [String: [ProposalFate.Field]]?) -> ProposalFate {
            ProposalFate.decide(change, .init(archive: [:], registry: ["e1": ["comment": "new", "name": "A"]], offered: offered))
        }
        XCTAssertEqual(at(["e1": [name]]), .live, "the rest of it is offered")
        XCTAssertEqual(at([:]), .noLongerOffered("e1"))
        XCTAssertEqual(at(nil), .live, "the export is not read yet")
    }

    func testAFieldThatShowsNoDifferenceSaysNothing() {
        let unseen = ProposalFate.Field(field: "function", held: "same", offered: "same")
        let comment = ProposalFate.Field(field: "comment", held: "old", offered: "new")
        func at(_ fields: [ProposalFate.Field], held: String, offered: [ProposalFate.Field]?) -> ProposalFate {
            var change = ProposalFate.Agreed(names: [], proposed: [:], read: [:], whole: false)
            change.entries = ["e1": fields]
            return ProposalFate.decide(change, .init(archive: [:], registry: ["e1": ["function": "same", "comment": held]],
                                                     offered: offered.map { ["e1": $0] } ?? [:]))
        }
        XCTAssertEqual(at([unseen], held: "old", offered: [unseen]), .live, "alone it is not held already")
        XCTAssertEqual(at([unseen], held: "old", offered: nil), .noLongerOffered("e1"))
        XCTAssertEqual(at([comment, unseen], held: "old", offered: [comment, unseen]), .live)
        XCTAssertEqual(at([comment, unseen], held: "old", offered: [comment]), .live)
        XCTAssertEqual(at([comment, unseen], held: "new", offered: [unseen]), .heldAlready)
    }
}
