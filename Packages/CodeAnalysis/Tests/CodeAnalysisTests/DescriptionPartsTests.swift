@testable import CodeAnalysis
import XCTest

final class DescriptionPartsTests: XCTestCase {
    func testThePiecesAreTheTextAgain() {
        for text in ["", "\n", "no heading", "# A\n\nx\n\n## One\n\n```\n## no\n```\ny\n# B\nz\n## One\nagain",
                     "## First\r\n\r\ncr lf\r\n", "## a\n\u{301}combining\n", "## long\n" + String(repeating: "é👩‍🔧", count: 400)] {
            let parts = DescriptionParts(text)
            XCTAssertEqual(parts.sections.map(\.text).joined().utf8.map { $0 }, Array(text.utf8), text)
            for bytes in [4, 7, 64, 6_000] {
                let pieces = parts.pieces(of: bytes)
                XCTAssertEqual(pieces.map(\.text).joined().utf8.map { $0 }, Array(text.utf8), "\(bytes): \(text)")
                XCTAssertTrue(pieces.allSatisfy { $0.text.utf8.count <= bytes && !$0.text.isEmpty })
            }
        }
    }

    func testASectionEndsWhereTheOwnerEndsIt() {
        let parts = DescriptionParts("# A\n\nx\n##  One \n```\n## no\n# no\n```\n# B\nz\n## Two\n")
        XCTAssertEqual(parts.sections.map(\.section), ["summary", "One", nil, "Two"])
    }
}
