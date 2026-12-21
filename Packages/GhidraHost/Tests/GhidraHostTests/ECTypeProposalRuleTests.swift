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
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins, module: module,
                                                  text: "typedef enum _KBC_CMD { KbcRead = 0x20 } KBC_CMD;"))
        let named = GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins, module: module,
                                                 text: "typedef enum _KBC_CMD { KbcRead = 0x20 // NM-D562 reads it\n} KBC_CMD;")
        XCTAssertTrue(named?.contains("NM-D562") == true, named ?? "nil")
        // A board's name inside another word is no mention of it.
        let origins2 = sidecar(["KBC_CMD": (other, "standard:i8042"), "EVT": (other, "board:D5")])
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins2, module: module,
                                                  text: "typedef enum _KBC_CMD { KbcD5Read = 0x20 } KBC_CMD;"))
        XCTAssertNotNil(GhidraHost.ecProposalRefusal(name: "KBC_CMD", origins: origins2, module: module,
                                                     text: "typedef enum _KBC_CMD { KbcRead = 0x20 // on D5\n} KBC_CMD;"))
    }

    func testAnotherBoardsTypeIsNoProposal() {
        let origins = sidecar(["EC_EVENT": (other, "board:NM-D562")])
        let refusal = GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                   text: "typedef enum _EC_EVENT { E1 = 1 } EC_EVENT;")
        XCTAssertTrue(refusal?.contains("suffix") == true, refusal ?? "nil")
    }

    func testTheModulesOwnBoardsTypeIsProposed() {
        // This module wrote another type of the board: it is that board's image.
        let origins = sidecar(["EC_EVENT": (other, "board:NM-D711"), "EC_FLAGS_NM_D711": (module, "board:NM-D711")])
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                  text: "typedef enum _EC_EVENT { E1 = 1, E2 = 2 } EC_EVENT;"))
    }

    /// A second image of the board that wrote none of its types — the chip
    /// read of NM-D711 — is known by its name or by a board type it holds.
    func testABoardsImageIsKnownByItsNameOrAHeldTypeOfTheBoard() {
        let origins = sidecar(["EC_EVENT": (other, "board:NM-D711"), "EC_FLAGS_NM_D711": (other, "board:NM-D711")])
        let text = "typedef enum _EC_EVENT { E1 = 1, E2 = 2 } EC_EVENT;"
        XCTAssertNotNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                     moduleName: "IT8227E EC (Legion 5 NM-D562)", text: text))
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                  moduleName: "IT8227E EC (Legion 5 Pro NM-D711, chip read 2026-12-01)", text: text))
        XCTAssertNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                  moduleName: "chip read", held: ["EC_FLAGS_NM_D711"], text: text))
        // A name that names another board decides: a held type of this one, taken by mistake, does not.
        let both = sidecar(["EC_EVENT": (other, "board:NM-D711"), "EC_FLAGS_NM_D711": (other, "board:NM-D711"),
                            "EC_FLAGS_NM_D562": (other, "board:NM-D562")])
        XCTAssertNotNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: both, module: module,
                                                     moduleName: "IT8227E EC (Legion 5 NM-D562)", held: ["EC_FLAGS_NM_D711"], text: text))
        // A board's name inside another word names no board.
        XCTAssertNotNil(GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                     moduleName: "XNM-D711", text: text))
    }

    func testATypeWithNoLibraryIsGivenOneFirst() {
        let origins = sidecar(["_EC_EVENT": (other, nil)])
        let refusal = GhidraHost.ecProposalRefusal(name: "EC_EVENT", origins: origins, module: module,
                                                   text: "typedef enum _EC_EVENT { E1 = 1 } EC_EVENT;")
        XCTAssertTrue(refusal?.contains("library") == true, refusal ?? "nil")
    }
}
