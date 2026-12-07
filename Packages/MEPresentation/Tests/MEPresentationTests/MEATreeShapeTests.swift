import XCTest
@testable import MEPresentation

/// `MEATree.shape`: what the panel compares to tell a re-show of the same tree
/// — whose open rows stay open — from a different one.
final class MEATreeShapeTests: XCTestCase {
    private func tree(_ leafTitle: String, extraLeaf: Bool = false) -> [MEANode] {
        var leaves = [MEANode(path: [0, 0], title: leafTitle)]
        if extraLeaf { leaves.append(MEANode(path: [0, 1], title: "more")) }
        return [MEANode(path: [0], title: "Region", children: leaves),
                MEANode(path: [1], title: "Manifest")]
    }

    /// Names arriving change titles, not the rows: the shape is the same.
    func testRenamedRowsKeepTheShape() {
        XCTAssertEqual(MEATree.shape(of: tree("FILE 0x0A")), MEATree.shape(of: tree("vfs/smip")))
        XCTAssertEqual(MEATree.shape(of: tree("x")), [2, 1, 0, 0])
    }

    /// A row more or fewer anywhere is another shape.
    func testAnotherRowIsAnotherShape() {
        XCTAssertNotEqual(MEATree.shape(of: tree("x")), MEATree.shape(of: tree("x", extraLeaf: true)))
        XCTAssertNotEqual(MEATree.shape(of: []), MEATree.shape(of: tree("x")))
    }
}
