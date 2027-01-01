import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// What a transfer learns of the library types its source holds (issue
/// f22a7c32), from two owners that answer `/v1/type` from prepared facts.
final class SiblingHeldTypesTests: XCTestCase {
    private struct Busy: Error {}

    private let review: [String: Any] = [
        "held": ["PORT", "PIN", "GONE", "UNNAMED"],
        "functions": ["0x400": ["signature": "void F(PORT *Port)", "locals": [["name": "X", "type": "GONE"]]]]]

    private func source(_ name: String) throws -> Data {
        switch name {
        case "PORT": Data(#"{"program": {"c": "typedef struct _PORT { PIN Pins[2]; } PORT;"}, "shared": {}}"#.utf8)
        case "PIN": Data(#"{"program": {"kind": "typedef"}, "shared": {}, "same": false}"#.utf8)
        case "GONE": Data(#"{"program": {"kind": "typedef"}, "shared": null}"#.utf8)
        default: throw Busy()
        }
    }

    /// TOOL_CONTRACTS §16.1 L7: another board's type stays behind, by its library, not by the two modules' boards.
    func testAnotherBoardsTypeIsLeftBehind() async throws {
        let (facts, left) = try await GhidraHost.heldFacts(review, source: source) { name in
            name == "PORT" ? Data(#"{"program": null, "other_boards": [{"name": "PIN", "board": "NM-D562", "brought_by": "PORT"}]}"#.utf8)
                : Data(#"{"program": null, "other_boards": []}"#.utf8)
        }
        XCTAssertEqual(left["PORT"], "other_board")
        XCTAssertNil(facts["PORT"])
    }

    func testOnlyWhatIsNamedIsAskedWithItsMembers() async throws {
        let (facts, left) = try await GhidraHost.heldFacts(review, source: source) { name in
            // Another category and words, the same type to the owner.
            name == "PIN" ? Data(#"{"program": {"path": "/x/PIN"}, "same": true, "held": false}"#.utf8)
                : Data(#"{"found": false, "program": null}"#.utf8)
        }
        XCTAssertEqual(facts.keys.sorted(), ["PIN", "PORT"])
        XCTAssertEqual(facts["PIN"], .init(inTarget: true, same: true))
        XCTAssertEqual(facts["PORT"]?.inTarget, false)
        XCTAssertEqual(left, ["GONE": "not_shared"])
    }

    /// A reviewed structure's fields: a library type the source took is the
    /// take's to bring, never written as the target's own; a function type the
    /// archive holds and the source did not take is written (cb62adea).
    func testATypeTheSourceTookIsNotWrittenAsTheTargetsOwn() async {
        let review: [String: Any] = ["held": ["PORT", "LOST"], "types": [
            ["name": "T_REC", "c": "typedef struct _T_REC { PORT Port; LOST Lost; T_REC_Step * Step; T_HERE Here; T_MUTE Mute; } T_REC;"]]]
        let answers = [
            "PORT": #"{"program": {"kind": "typedef", "c": "typedef struct _PORT { UINT8 A; } PORT;"}, "shared": {}}"#,
            "LOST": #"{"program": {"kind": "typedef", "c": "typedef struct _LOST { UINT8 A; } LOST;"}, "shared": null}"#,
            "T_REC_Step": #"{"program": {"kind": "function", "c": "UINT32 T_REC_Step(void);"}, "shared": {}}"#,
            "T_MUTE": #"{"program": {"kind": "typedef", "c": "typedef UINT8 T_MUTE;"}, "shared": {}}"#,
            "T_HERE": #"{"program": {"kind": "typedef", "c": "typedef UINT8 T_HERE;"}, "shared": {}}"#]
        let facts = await GhidraHost.typeFacts(review, source: { answers[$0].map { Data($0.utf8) } },
                                               target: { name in
            // T_MUTE's read fails: nothing is written over what may be there.
            name == "T_MUTE" ? nil : Data((name == "T_HERE" ? answers[name]! : #"{"found": false, "program": null}"#).utf8)
        })
        XCTAssertEqual(facts.keys.sorted(), ["LOST", "T_REC_Step"])
        XCTAssertEqual(facts["T_REC_Step"]?.c, "typedef UINT32 T_REC_Step(void);")
    }

    /// TOOL_CONTRACTS §16 T8: a second name shows the description of the type
    /// it names, which a write of the name would be refused for (ea8452c5).
    func testASecondNamesDescriptionIsNotCarried() async {
        let review: [String: Any] = ["types": [["name": "N", "c": "typedef struct _N { int A; } N;"],
                                               ["name": "M", "c": "typedef N M;"]]]
        let answers = [
            "N": #"{"program": {"kind": "typedef", "description": "What.", "described_on": "_N"}}"#,
            "M": #"{"program": {"kind": "typedef", "description": "What."}}"#]
        let facts = await GhidraHost.typeFacts(review, source: { answers[$0].map { Data($0.utf8) } },
                                               target: { _ in Data(#"{"program": null}"#.utf8) })
        XCTAssertEqual(facts["N"]?.description, "What.")
        XCTAssertNotNil(facts["M"])
        XCTAssertNil(facts["M"]?.description)
    }

    /// A target that cannot answer is not one without the type: its own,
    /// changed text would be written over.
    func testAFailedReadEndsTheTransfer() async throws {
        do {
            _ = try await GhidraHost.heldFacts(review, source: source) { _ in throw Busy() }
            XCTFail("a read that failed was taken for an answer")
        } catch is Busy {}
    }
}
