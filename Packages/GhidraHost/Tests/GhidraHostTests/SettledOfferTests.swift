import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A dry run settles nothing, so its offers get the links the publish will
/// make, on the functions and on what they call (`Design/TOOL_CONTRACTS.md` §7.6).
final class SettledOfferTests: XCTestCase {
    func testADryRunsOffersNameTheLinksOfAfterThePublish() throws {
        let body = LibraryBody(size: 0x20, full: "00000000000000aa", specific: "0000000000000001")
        func callee(_ address: String, _ entry: String?) -> LibraryCallee {
            LibraryCallee(name: "Callee", body: "20-callee", entry: entry, address: address)
        }
        let caller = LibraryProposal(body: body, name: "Caller", kind: "edk2", address: "0x100", entry: Data("{}".utf8),
                                     callees: [callee("0x200", nil), callee("0x300", "old"), callee("0x400", "left"), callee("0x500", "kept")])
        func step(_ address: String, _ id: String) -> GhidraHost.LibraryStep {
            .init(address: address, name: "FUN", entryName: "Callee", id: id, version: 1, state: "applied")
        }
        var settled = GhidraHost.LibrarySettlement()
        settled.link = [step("0x200", "linked")]
        settled.move = [step("0x300", "moved")]
        settled.leave = [.init(address: "0x400", id: "left", name: "Callee", version: 1, why: "callee")]
        let after = try XCTUnwrap(settled.offers([caller]).first)
        XCTAssertEqual(after.callees?.map(\.entry), ["linked", "moved", nil, "kept"])
    }
}
