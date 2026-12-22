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

    /// A dump's differences as (module, instead) pairs, the place left out.
    private func told(_ union: CatalogUnion, _ dump: String) -> [[SHA256Digest?]] {
        (union.differs[digest(dump)] ?? []).map { [$0.module, $0.instead] }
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
        XCTAssertEqual(told(union, "b"), [[digest("Y"), nil]])
        XCTAssertEqual(union.differs[digest("b")]?.first?.at?.path, ["Volume", "2"])
    }

    /// Another module in a place: each dump names the one it holds there
    /// instead of the other's, and neither is said to lack it.
    func testAnotherModuleInAPlaceIsNamedInsteadOfTheOther() {
        let union = CatalogUnion([composition("a", [entry("X", at: "1")]),
                                  composition("b", [entry("Z", at: "1")])])
        XCTAssertEqual(union.members.count, 2)
        XCTAssertEqual(told(union, "a"), [[digest("X"), digest("Z")]])
        XCTAssertEqual(told(union, "b"), [[digest("Z"), digest("X")]])
    }

    /// A volume twice in one dump, every name the same in both copies (a
    /// recovery copy): module M in both is two places (C2); a second dump with
    /// M in only one copy is told which copy lacks it.
    func testTwoCopiesOfAVolumeAreTwoPlaces() {
        func copy(_ occurrence: Int) -> CatalogEntry {
            CatalogEntry(module: digest("M"), name: "M", kind: "PEIM", path: ["FV_MAIN", "M", "PE32 image"],
                         occurrence: [occurrence, 0, 0])
        }
        let union = CatalogUnion([composition("a", [copy(0), copy(1)]), composition("b", [copy(0)])])
        XCTAssertEqual(union.members.count, 1)
        XCTAssertEqual(union.members[0].places.map(\.occurrence), [[0, 0, 0], [1, 0, 0]])
        XCTAssertEqual(union.differs[digest("a")], [])
        XCTAssertEqual(told(union, "b"), [[digest("M"), nil]])
        XCTAssertEqual(union.differs[digest("b")]?.first?.at?.occurrence, [1, 0, 0])
    }

    /// Another module in one copy only: `instead` pairs the two that stand
    /// at the same place, never across copies.
    func testInsteadPairsModulesOfOnePlace() {
        func at(_ module: String, _ occurrence: Int) -> CatalogEntry {
            CatalogEntry(module: digest(module), name: "M", kind: "PEIM", path: ["FV_MAIN", "M", "PE32 image"],
                         occurrence: [occurrence, 0, 0])
        }
        let union = CatalogUnion([composition("a", [at("M", 0), at("M", 1)]), composition("b", [at("M", 0), at("N", 1)])])
        XCTAssertEqual(told(union, "b"), [[digest("N"), digest("M")]])
        XCTAssertEqual(union.differs[digest("b")]?.first?.at?.occurrence, [1, 0, 0])
        XCTAssertEqual(told(union, "a"), [[digest("M"), digest("N")]])
    }

    func testAModuleInTwoPlacesHasBoth() {
        let union = CatalogUnion([composition("a", [entry("X", at: "1"), entry("X", at: "2")])])
        XCTAssertEqual(union.members.count, 1)
        XCTAssertEqual(union.members[0].places.map(\.path), [["Volume", "1"], ["Volume", "2"]])
    }
}
