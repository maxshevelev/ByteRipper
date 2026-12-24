import Foundation
import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS §7.6, `board_type`: what an entry's text names. In memory.
final class BoardTypesInEntriesTests: XCTestCase {
    private let origins: [String: Any] = [
        "_NM_PINS": ["library": "board:NM-D562"], "NM_PINS_Chip": ["library": "ite"], "GPIO_CTRL": ["library": "ite"], "BARE": [:],
    ]

    private func named(_ entry: [String: Any]) throws -> [String] {
        GhidraHost.boardTypes(in: try JSONSerialization.data(withJSONObject: entry), origins: origins,
                              types: ["NM_PINS_Net", "NM_PINS_Chip"]).map(\.type)
    }

    func testEachPlaceATypeIsNamedIn() throws {
        XCTAssertEqual(try named(["signature": "void F(NM_PINS *Pins)"]), ["NM_PINS"], "by the tag's record")
        XCTAssertEqual(try named(["return_type": "NM_PINS *"]), ["NM_PINS"])
        XCTAssertEqual(try named(["params": [["type": "NM_PINS[4]"]]]), ["NM_PINS"])
        XCTAssertEqual(try named(["locals": [["type": "_NM_PINS"]]]), ["_NM_PINS"])
        XCTAssertEqual(try named(["equates": [["enum": "NM_PINS"]]]), ["NM_PINS"])
        XCTAssertEqual(try named(["function": ["c": "x = ((NM_PINS_Net *)p)->Id;"]]), ["NM_PINS_Net"], "a part is its structure's")
    }

    func testWhatNamesNone() throws {
        XCTAssertEqual(try named(["signature": "GPIO_CTRL F(BARE *A, NM_PINS_Chip *B, NM_PINSET C)"]), [])
        XCTAssertEqual(try named(["function": ["c": "/* NM_PINS */ f(\"NM_PINS \\\" NM_PINS\"); // NM_PINS\n g();"]]), [],
                       "a comment or a string names no type")
        XCTAssertEqual(try named(["function": ["c": "NM_PINS_Init(p->NM_PINS_Count);"]]), [], "a function and a field are no types")
        XCTAssertEqual(try named(["function": ["c": "if (c == '\"') { ((NM_PINS *)p)->A = '\"'; }"]]), ["NM_PINS"])
        XCTAssertEqual(try named(["plate": "as NM_PINS of the board"]), [])
    }
}
