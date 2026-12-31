import CodeAnalysis
import ECImage
import XCTest
@testable import GhidraHost

/// Where an EC module's `ram` block lies, as the pass is told, the project
/// keeps it and `ghidra_create` answers it (TOOL_CONTRACTS §18 W11). In
/// memory: the reading of the reset code is ECImage's, and tested there.
final class ECDataRAMAnswerTests: XCTestCase {
    private func state(_ ram: ECModuleFacts.RAM?, family: String = "ite-nds32") -> ProjectState {
        let facts = ECModuleFacts(family: family, extent: 0x5BBC, extentSource: "heuristic", sliceSize: 0x8000,
                                  rawSHA256: "", masked: [], chipRead: false, hostUpdateSize: nil, signature: nil, ram: ram)
        return ProjectState(schema: 1, project: "p",
                            module: .init(sha256: String(repeating: "0", count: 64), size: 0x5BBC, name: "EC", kind: "EC",
                                          phase: nil, bits: 32, ec: facts),
                            program: "EC.bin", madeWith: .init(ghidra: "12.2", types: nil, passes: [GhidraHost.ecPass]),
                            source: nil, archive: nil, createdAt: "2026-12-29T00:00:00Z", reviewed: false, published: nil)
    }

    func testARangeTheResetCodeGaveIsAnsweredWithoutAWarning() throws {
        let made = state(.init(start: 0x100000, end: 0x10F800, from: "reset_code"))
        let said = GhidraHost.ecCreated(made)
        XCTAssertEqual(said["ram"] as? [String: String], ["start": "0x100000", "end": "0x10F800", "from": "reset_code"])
        XCTAssertNil(said["warnings"])
        XCTAssertEqual(GhidraHost.ecRAM(made, .iteNDS32), 0x100000..<0x10F800)
        let kept = try JSONDecoder().decode(ProjectState.self, from: JSONEncoder().encode(made))
        XCTAssertEqual(kept.module.ec?.ram, made.module.ec?.ram)
    }

    func testAnAssumedRangeIsWarnedOf() {
        let said = GhidraHost.ecCreated(state(.init(start: 0x80000, end: 0x83000, from: "family", doubt: "no stack pointer")))
        XCTAssertEqual((said["warnings"] as? [[String: Any]])?.map { $0["code"] as? String }, ["ec_ram_assumed"])
        let open = GhidraHost.ecCreated(state(.init(start: 0x104000, end: 0x10F800, from: "reset_code", doubt: "only gp")))
        XCTAssertEqual((open["warnings"] as? [[String: Any]])?.map { $0["code"] as? String }, ["ec_ram_uncertain"])
        // An 8051's XDATA is the family's by its core: nothing assumed.
        XCTAssertNil(GhidraHost.ecCreated(state(.init(start: 0xF00000, end: 0xF01000, from: "family"), family: "ite-8051"))["warnings"])
    }

    /// W15: a carry reads an 8051 module's review only where it gives each
    /// bank's places addresses of their own (issue b428438a).
    func testAnEightyFiftyOnesReviewByOffsetsIsNotCarriedFrom() {
        for family in ["ite-8051", "ene-8051"] {
            XCTAssertFalse(GhidraHost.tellsBanksApart(["functions": [:]], state(nil, family: family)), family)
            XCTAssertTrue(GhidraHost.tellsBanksApart(["addresses": "linear"], state(nil, family: family)), family)
        }
        XCTAssertTrue(GhidraHost.tellsBanksApart(["functions": [:]], state(nil)))
        // What its keys did not misplace is still compared with.
        let old: [String: Any] = ["functions": [:], "data": [:], "equates": [:], "comments": [], "types": []]
        XCTAssertEqual(Set(GhidraHost.trusted(old, state(nil, family: "ene-8051")).keys), ["comments", "types"])
        XCTAssertEqual(GhidraHost.trusted(old, state(nil)).count, 5)
    }

    func testAModuleMadeBeforeHasTheFamilysRange() {
        XCTAssertTrue(GhidraHost.ecCreated(state(nil)).isEmpty)
        XCTAssertEqual(GhidraHost.ecRAM(state(nil), .iteNDS32), 0x80000..<0x83000)
    }
}
