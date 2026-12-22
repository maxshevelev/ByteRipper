import XCTest
@testable import CodeAnalysis

/// A firmware's composition is the union of its dumps' (CATALOG C4): each
/// module marked with the dumps that hold it, and each dump saying how it
/// differs from the rest; nothing is picked.
final class CatalogUnionTests: XCTestCase {
    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }

    private func entry(_ module: String, at path: String) -> CatalogEntry {
        CatalogEntry(module: digest(module), name: module, kind: "PEIM", path: ["Volume", path])
    }

    private func composition(_ dump: String, _ entries: [CatalogEntry]) -> CatalogComposition {
        CatalogComposition(dump: digest(dump), profile: .uefi, walk: 1, entries: entries)
    }

    func testDumpsThatAgreeDifferInNothing() {
        let union = CatalogUnion([composition("a", [entry("X", at: "1"), entry("Y", at: "2")]),
                                  composition("b", [entry("X", at: "1"), entry("Y", at: "2")])])
        XCTAssertEqual(union.members.map(\.module), [digest("X"), digest("Y")])
        XCTAssertEqual(union.members[0].dumps, [digest("a"), digest("b")].sorted { $0.hex < $1.hex })
        XCTAssertEqual(union.differs[digest("a")], [])
        XCTAssertEqual(union.differs[digest("b")], [])
    }

    func testAModuleOneDumpLacksIsMarked() {
        let union = CatalogUnion([composition("a", [entry("X", at: "1"), entry("Y", at: "2")]),
                                  composition("b", [entry("X", at: "1")])])
        XCTAssertEqual(union.members.first { $0.module == digest("Y") }?.dumps, [digest("a")])
        XCTAssertEqual(union.differs[digest("a")], [])
        XCTAssertEqual(union.differs[digest("b")], [CatalogDifference(module: digest("Y"))])
    }

    /// Another module in a place: each dump names the one it holds there
    /// instead of the other's, and neither is said to lack it.
    func testAnotherModuleInAPlaceIsNamedInsteadOfTheOther() {
        let union = CatalogUnion([composition("a", [entry("X", at: "1")]),
                                  composition("b", [entry("Z", at: "1")])])
        XCTAssertEqual(union.members.count, 2)
        XCTAssertEqual(union.differs[digest("a")], [CatalogDifference(module: digest("X"), instead: digest("Z"))])
        XCTAssertEqual(union.differs[digest("b")], [CatalogDifference(module: digest("Z"), instead: digest("X"))])
    }

    func testAModuleInTwoPlacesHasBoth() {
        let union = CatalogUnion([composition("a", [entry("X", at: "1"), entry("X", at: "2")])])
        XCTAssertEqual(union.members.count, 1)
        XCTAssertEqual(union.members[0].places.map(\.path), [["Volume", "1"], ["Volume", "2"]])
    }
}
