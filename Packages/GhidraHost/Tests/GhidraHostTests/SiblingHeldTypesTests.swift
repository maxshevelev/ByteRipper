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

    /// A target that cannot answer is not one without the type: its own,
    /// changed text would be written over.
    func testAFailedReadEndsTheTransfer() async throws {
        do {
            _ = try await GhidraHost.heldFacts(review, source: source) { _ in throw Busy() }
            XCTFail("a read that failed was taken for an answer")
        } catch is Busy {}
    }
}
