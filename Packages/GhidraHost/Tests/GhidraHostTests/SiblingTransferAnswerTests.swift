import CodeAnalysis
import Foundation
import ECImage
import XCTest
@testable import GhidraHost

/// What a carry answers of the writes the target's owner refused.
final class SiblingTransferAnswerTests: XCTestCase {
    func testARefusedLocalIsLeftNotFailed() throws {
        var plan = SiblingTransfer.Plan()
        var failures: [[String: Any]] = [
            ["what": "local", "place": "0x700:a1:4@0x714", "error": "no local at a1:4 first used at 0x714",
             "refused": true, "name": "Mask", "code": "no_variable"],
            ["what": "local", "place": "0x700:a2:4@0x718", "error": "owner down", "name": "Count"],
            ["what": "plate comment", "place": "0x700", "error": "lease lost"]]
        GhidraHost.listRefusedLocals(&failures, in: &plan)
        XCTAssertEqual(failures.map { $0["what"] as? String }, ["local", "plate comment"],
                       "a call that failed whole stays a failure")
        XCTAssertNil(failures[0]["name"])
        let answer = GhidraHost.transferAnswer(plan, dryRun: false, written: 0, failures: failures,
                                               source: try XCTUnwrap(SHA256Digest(hex: String(repeating: "a", count: 64))),
                                               revision: 1, previousRevision: nil, carriedFrom: "Carried from X rev 1")
        let left = try XCTUnwrap((answer["unplaced"] as? [[String: Any]])?.first)
        XCTAssertEqual(left["reason"] as? String, "not_taken")
        XCTAssertEqual(left["what"] as? String, "local Mask")
        XCTAssertEqual(left["source"] as? String, "0x700:a1:4@0x714")
        XCTAssertEqual(left["detail"] as? String, "no local at a1:4 first used at 0x714")
        // The summary alone says which refusal it was, how often, and shows one.
        let summary = GhidraHost.transferSummary(answer)
        XCTAssertEqual(summary["unplaced_by_reason"] as? [String: Int], ["not_taken: no_variable": 1])
        let example = (summary["unplaced_examples"] as? [String: [String: Any]])?["not_taken: no_variable"]
        XCTAssertEqual(example?["detail"] as? String, "no local at a1:4 first used at 0x714")
    }

    /// TOOL_CONTRACTS §18 W16.
    func testTheShortAnswerNamesWhatIsNotCarried() {
        let summary = GhidraHost.transferSummary(["not_carried": ["groups", "origin"], "conflicts": [["what": "x"]]])
        XCTAssertEqual(summary["not_carried"] as? [String], ["groups", "origin"])
        XCTAssertEqual(summary["conflicts"] as? Int, 1)
    }

    func testTheNumbersXDATASharesWithCodeAreTheFamilys() {
        XCTAssertEqual(GhidraHost.sharedNumbers(.ite8051), [0..<0x1000, 0x1000..<0x4000])
        XCTAssertEqual(GhidraHost.sharedNumbers(.ene8051), [0xE800..<0xFC00, 0..<0x3000, 0xFC00..<0x10000])
        XCTAssertEqual(GhidraHost.sharedNumbers(.iteNDS32), [])
        XCTAssertEqual(GhidraHost.ownSpaceColumns("eflash_area", .ene8051), ["address"])
        XCTAssertEqual(GhidraHost.ownSpaceColumns("gpio", .ene8051), [])
        XCTAssertEqual(GhidraHost.ownSpaceColumns("eflash_area", .iteNDS32), [])
    }
}
