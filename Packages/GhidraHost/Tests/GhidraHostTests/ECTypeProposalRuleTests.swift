import Foundation
import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS §16.1 L2: an EC module proposes a type of its own that
/// differs from the archive's only when the archive's type is no other
/// board's — a chip's, a standard's or a vendor's naming no board, or its own
/// board's — and a type with no library is given one first. In memory: the
/// rule reads the archive's sidecar and the proposed text.
final class ECTypeProposalRuleTests: XCTestCase {
    private let module = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)

    private func sidecar(_ entries: [String: (String, String?)]) -> [String: Any] {
        entries.mapValues { value in
            var entry: [String: Any] = ["module": value.0, "at": "2026-12-21T00:00:00Z"]
            if let library = value.1 { entry["library"] = library }
            return entry
        }
    }

    func testAChipsTypeIsProposedWhenTheTextNamesNoBoard() {
        let origins = sidecar(["KBC_CMD": (other, "standard:i8042"), "EVT_NM_D562": (other, "board:NM-D562")])
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins, boards: [],
                                                  text: "typedef enum _KBC_CMD { KbcRead = 0x20 } KBC_CMD;"))
        let named = GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins, boards: [],
                                                 text: "typedef enum _KBC_CMD { KbcRead = 0x20 // NM-D562 reads it\n} KBC_CMD;")
        XCTAssertTrue(named?.contains("NM-D562") == true, named ?? "nil")
        // A board's name inside another word is no mention of it.
        let origins2 = sidecar(["KBC_CMD": (other, "standard:i8042"), "EVT": (other, "board:D5")])
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins2, boards: [],
                                                  text: "typedef enum _KBC_CMD { KbcD5Read = 0x20 } KBC_CMD;"))
        XCTAssertNotNil(GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins2, boards: [],
                                                     text: "typedef enum _KBC_CMD { KbcRead = 0x20 // on D5\n} KBC_CMD;"))
    }

    func testAnotherBoardsTypeIsNoProposal() {
        let origins = sidecar(["EC_EVENT": (other, "board:NM-D562")])
        let refusal = GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, boards: [],
                                                   text: "typedef enum _EC_EVENT { E1 = 1 } EC_EVENT;")
        XCTAssertTrue(refusal?.contains("suffix") == true, refusal ?? "nil")
    }

    /// The board is the catalogue's word (L7): not the module's name, nor what it wrote or holds.
    func testTheModulesBoardIsTheCatalogues() {
        let origins = sidecar(["EC_EVENT": (other, "board: NM-D711 "), "EC_FLAGS_NM_D711": (module, "board:NM-D711")])
        let text = "typedef enum _EC_EVENT { E1 = 1, E2 = 2 } EC_EVENT;"
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, boards: ["nm-d711"], text: text))
        let unknown = GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, boards: [], text: text)
        XCTAssertTrue(unknown?.contains("code_catalog_link") == true, unknown ?? "nil")
        let another = GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, boards: ["nm-d562"], text: text)
        XCTAssertTrue(another?.contains("NM-D562") == true, another ?? "nil")
    }

    func testWhatStaysTheModulesIsNoReplacement() {
        let merged = GhidraHost.TypesMerged(Data(#"""
            {"conflicts": ["A", "B", "C"], "origins": {"A": "withdrawn A", "B": "other_board NM-D562 PINS", "C": "abc"},
             "board_members": [{"name": "CHIP", "library": "ite", "member": "NET", "member_library": "board:NM-D562"}]}
            """#.utf8))
        XCTAssertEqual(merged.replacements, ["C"])
        XCTAssertEqual(merged.boardMembers.map(\.member), ["NET"])
    }

    func testATypeWithNoLibraryIsGivenOneFirst() {
        let origins = sidecar(["_EC_EVENT": (other, nil)])
        let refusal = GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, boards: [],
                                                   text: "typedef enum _EC_EVENT { E1 = 1 } EC_EVENT;")
        XCTAssertTrue(refusal?.contains("library") == true, refusal ?? "nil")
    }
}
