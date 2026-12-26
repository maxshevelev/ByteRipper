import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS §16.1 L2: what a proposal's C leaves out of the archive's
/// version: an enum member is refused, a comment is filled in, a field is named.
final class TypeTextTests: XCTestCase {
    private func values(_ lines: String...) -> String { "enum E {\n" + lines.map { "    " + $0 }.joined(separator: "\n") + "\n}" }
    private func fields(_ lines: String..., kind: String = "struct") -> String {
        "typedef \(kind) _S {\n" + lines.map { "    " + $0 }.joined(separator: "\n") + "\n} /* size 0x10 */ S;"
    }

    func testAnEnumMemberWithoutASuccessorIsNamed() {
        func gone(_ archive: String, _ proposed: String) -> [String] { TypeText.membersGone(archive: archive, proposed: proposed) }
        let two = values("A = 0x1,", "B = 0x2")
        XCTAssertEqual(gone(two, values("A = 0x1")), ["B"])
        XCTAssertEqual(gone(two, values("A = 0x2")), ["B"], "A's name and B's value are both there, one member is not")
        XCTAssertEqual(gone(values("A = 0x1,", "ALIAS = 0x1"), values("A = 0x1")), ["ALIAS"])
        XCTAssertEqual(gone(two, values("A = 0x1,", "C = 0x2")), [], "renamed")
        XCTAssertEqual(gone(two, values("A = 0x1,", "B = 0x3")), [], "another value")
        XCTAssertEqual(gone(two, values("A = 0x2,", "B = 0x1")), [], "values changed round")
    }

    func testACommentLeftOutIsFilledIn() {
        let filled = TypeText.filled(archive: values("A = 0x1, // first", "B = 0x2 // second"), proposed: values("A = 0x1,", "B = 0x3 // third"))
        XCTAssertEqual(filled.c, values("A = 0x1, // first", "B = 0x3 // third"))
        XCTAssertEqual(filled.kept, ["A"])
        let renamed = TypeText.filled(archive: values("A = 0x1, // first", "B = 0x2"), proposed: values("Z = 0x1,", "B = 0x2"))
        XCTAssertEqual(renamed.c, values("Z = 0x1, // first", "B = 0x2"), "the successor has it")

        let archive = fields("/* 0x00 */ UINT32 Size; // bytes", "/* 0x04 */ UINT8 * Next; // the next one")
        let moved = fields("/* 0x00 */ UINT32 Size;", "/* 0x08 */ UINT8 * Next; // where it goes on")
        let kept = TypeText.filled(archive: archive, proposed: moved)
        XCTAssertEqual(kept.c, fields("/* 0x00 */ UINT32 Size; // bytes", "/* 0x08 */ UINT8 * Next; // where it goes on"))
        XCTAssertEqual(kept.kept, ["Size"])
        XCTAssertEqual(TypeText.filled(archive: kept.c, proposed: kept.c).kept, [], "nothing left to fill")
        XCTAssertEqual(TypeText.filled(archive: "typedef UINT8 S;", proposed: "typedef UINT16 S;").c, "typedef UINT16 S;")
    }

    func testAMigrationsEnumKeepsTheArchivesOtherMembers() {
        let archive = values("A = 0x1,", "B = 0x2, // second", "C = 0x3")
        let filled = TypeText.filled(archive: archive, proposed: values("A = 0x1,", "C = 0x3 // third"), members: true)
        XCTAssertEqual(filled.c, values("A = 0x1,", "B = 0x2, // second", "C = 0x3 // third"))
        XCTAssertEqual(filled.kept, ["B"])
        XCTAssertEqual(TypeText.filled(archive: archive, proposed: values("A = 0x1,", "B = 0x2"), members: true).c, values("A = 0x1,", "B = 0x2, // second", "C = 0x3"))
    }

    func testAFieldLeftOutIsNamed() {
        func gone(_ archive: String, _ proposed: String) -> [String] { TypeText.fieldsGone(archive: archive, proposed: proposed) }
        let archive = fields("/* 0x00 */ UINT32 Size;", "/* 0x04 */ int (*Run)(int A);", "/* 0x08 */ UINT8 Data[8];")
        XCTAssertEqual(gone(archive, fields("/* 0x00 */ UINT32 Size;", "/* 0x08 */ UINT8 Data[8];")), ["Run"])
        XCTAssertEqual(gone(archive, fields("/* 0x00 */ UINT32 Size;", "/* 0x04 */ UINT32 Unknown04;", "/* 0x08 */ UINT8 Data[8];")),
                       ["Run"], "a placeholder is no successor")
        XCTAssertEqual(gone(archive, fields("/* 0x00 */ UINT32 Length;", "/* 0x04 */ int (*Run)(int A);", "/* 0x08 */ UINT8 Data[8];")),
                       [], "renamed")
        XCTAssertEqual(gone(archive, fields("/* 0x00 */ UINT32 Size;", "/* 0x08 */ int (*Run)(int A);", "/* 0x0C */ UINT8 Data[4];")),
                       [], "moved")
        XCTAssertEqual(gone(archive, fields("/* 0x00 */ int (*Run)(int A);", "/* 0x04 */ UINT8 Data[8];")), ["Size"],
                       "dropped, and the next moved up")
        let bits = fields("UINT8 On : 1;", "UINT8 Mode : 3;", "UINT8 : 4;")
        XCTAssertEqual(gone(bits, fields("UINT8 On : 1;", "UINT8 : 7;")), ["Mode"])
        XCTAssertEqual(gone(bits, fields("UINT8 On : 1;", "UINT8 Speed : 3;", "UINT8 : 4;")), [])
    }

    func testAPlaceholderInAFieldsPlaceIsNoRename() {
        let archive = fields("/* 0x00 */ UINT32 A;", "/* 0x04 */ UINT32 B;")
        for name in ["Unknown04", "UNKNOWN04", "field_0x4", "Padding"] {
            XCTAssertEqual(TypeText.fieldsGone(archive: archive, proposed: fields("/* 0x00 */ UINT32 A;", "/* 0x04 */ UINT32 \(name);")),
                           ["B"], name)
        }
    }

    func testAUnionsMemberLeftOutIsNamed() {
        let archive = fields("/* 0x00 */ UINT32 Word;", "/* 0x00 */ UINT8 Bytes[4];", kind: "union")
        XCTAssertEqual(TypeText.fieldsGone(archive: archive, proposed: fields("/* 0x00 */ UINT32 Word;", kind: "union")), ["Bytes"])
        XCTAssertEqual(TypeText.fieldsGone(archive: archive, proposed: fields("/* 0x00 */ UINT32 Word;", "/* 0x00 */ UINT8 Raw[4];",
                                                                              kind: "union")), [], "renamed")
    }

    func testARenamedFieldKeepsItsComment() {
        let archive = fields("/* 0x00 */ UINT32 Size; // in bytes", "/* 0x04 */ UINT32 Next; // the next")
        let filled = TypeText.filled(archive: archive, proposed: fields("/* 0x00 */ UINT32 Length;", "/* 0x04 */ UINT32 Unknown04;"))
        XCTAssertEqual(filled.c, fields("/* 0x00 */ UINT32 Length; // in bytes", "/* 0x04 */ UINT32 Unknown04;"))
        XCTAssertEqual(filled.kept, ["Length"])
    }

    func testAnEnumOfTheArchiveMayHaveMembersMore() {
        let one = values("A = 0x1"), two = values("A = 0x1, // first", "B = 0x2")
        XCTAssertTrue(TypeText.holdsLayout(two, of: one))
        XCTAssertFalse(TypeText.holdsLayout(one, of: two))
        XCTAssertFalse(TypeText.holdsLayout(values("A = 0x2,", "B = 0x3"), of: one))
        XCTAssertFalse(TypeText.holdsLayout(nil, of: one))
    }
}
