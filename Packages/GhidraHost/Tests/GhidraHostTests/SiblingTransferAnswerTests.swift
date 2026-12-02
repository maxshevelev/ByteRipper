import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// What a carry answers of the writes the target's owner refused.
final class SiblingTransferAnswerTests: XCTestCase {
    func testARefusedLocalIsLeftNotFailed() throws {
        var plan = SiblingTransfer.Plan()
        var failures: [[String: Any]] = [
            ["what": "local", "place": "0x700:a1:4@0x714", "error": "no local at a1:4 first used at 0x714"],
            ["what": "plate comment", "place": "0x700", "error": "lease lost"]]
        GhidraHost.listRefusedLocals(&failures, in: &plan)
        XCTAssertEqual(failures.map { $0["what"] as? String }, ["plate comment"], "any other failure stays one")
        let answer = GhidraHost.transferAnswer(plan, dryRun: false, written: 0, failures: failures,
                                               source: try XCTUnwrap(SHA256Digest(hex: String(repeating: "a", count: 64))),
                                               revision: 1, previousRevision: nil, carriedFrom: "Carried from X rev 1")
        let left = try XCTUnwrap((answer["unplaced"] as? [[String: Any]])?.first)
        XCTAssertEqual(left["reason"] as? String, "not_taken")
        XCTAssertEqual(left["source"] as? String, "0x700:a1:4@0x714")
        XCTAssertEqual(left["detail"] as? String, "no local at a1:4 first used at 0x714")
    }
}
