import AgentKit
import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS M16 (issue 32373792), and what `ghidra_type_propose` takes.
final class RecordIDTests: XCTestCase {
    func testANewIdNeverReadsAsANumber() {
        for _ in 0..<2000 {
            let id = RecordID.new()
            XCTAssertEqual(id.count, 8)
            XCTAssertTrue(id.allSatisfy { $0.isHexDigit && !$0.isUppercase }, id)
            XCTAssertTrue(id.first!.isLetter && Double(id) == nil, id)
        }
    }

    func testAnOlderIdIsTakenInTheFormThatIsNoNumber() throws {
        for text in ["775940e3", "id-775940e3", " ID-775940E3 "] {
            XCTAssertEqual(try AgentArguments(["id": .string(text)]).recordID("id"), "775940e3")
        }
        XCTAssertNil(try AgentArguments([:]).optionalRecordID("id"))
        XCTAssertThrowsError(try AgentArguments([:]).recordID("id"))
        XCTAssertThrowsError(try AgentArguments(["id": .int(64897108)]).recordID("id")) {
            XCTAssertTrue("\($0)".contains("id-775940e3"), "\($0)")
        }
    }

    func testDescriptionsAreTakenAsAnObjectOrItsText() {
        let object = JSONValue.object(["SMB_ADDR": .string("An address.")])
        XCTAssertEqual(GhidraTools.descriptions(object), ["SMB_ADDR": .string("An address.")])
        XCTAssertEqual(GhidraTools.descriptions(.string(#" {"SMB_ADDR": "An address."}"#)), ["SMB_ADDR": .string("An address.")])
        for text in ["An address.", "{ not an object", ""] { XCTAssertNil(GhidraTools.descriptions(.string(text))) }
    }

    /// Issue 86b3be01: agreed, it was closed as held already.
    func testAProposalOfALayoutTheArchiveHasIsRefused() {
        let c = "typedef enum _A {\n    One = 1 // first\n} A;", other = c.replacingOccurrences(of: "first", with: "the first")
        let same = GhidraHost.layoutsHeld(["A"], module: ["A": c], archive: ["A": c], entries: 0)
        XCTAssertTrue(same?.contains("A differs in its description") == true, same ?? "nil")
        let comment = GhidraHost.layoutsHeld(["A"], module: ["A": other], archive: ["A": c], entries: 0)
        XCTAssertTrue(comment?.contains("comments") == true, comment ?? "nil")
        XCTAssertNil(GhidraHost.layoutsHeld(["A"], module: ["A": c], archive: ["A": c], entries: 1))
        let more = c.replacingOccurrences(of: "One = 1", with: "One = 2")
        XCTAssertNil(GhidraHost.layoutsHeld(["A"], module: ["A": more], archive: ["A": c], entries: 0))
        XCTAssertNil(GhidraHost.layoutsHeld([], module: [:], archive: [:], entries: 0))
    }
}
