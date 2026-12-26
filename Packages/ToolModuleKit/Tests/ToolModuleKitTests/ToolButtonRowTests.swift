import AppKit
import XCTest
@testable import ToolModuleKit

@MainActor
final class ToolButtonRowTests: XCTestCase {
    private let badge = ToolButtonRow.Item(natural: 60, minimum: 32)
    private let wide = ToolButtonRow.Item(natural: 90, minimum: 32)
    private let glyph = ToolButtonRow.Item(natural: 18, minimum: 18)

    private func widths(_ items: [ToolButtonRow.Item], in width: CGFloat) -> [CGFloat] {
        ToolButtonRow.widths(of: items, spacing: 4, in: width)
    }

    func testWithRoomEveryButtonHasItsOwnWidth() {
        assertWidths(widths([badge, wide, glyph], in: 176), [60, 90, 18])
        assertWidths(widths([badge, wide, glyph], in: 500), [60, 90, 18])
    }

    func testBadgesShrinkInProportionAndGlyphsDoNot() {
        assertWidths(widths([badge, wide, glyph], in: 146), [48, 72, 18])
    }

    func testABadgeAtItsMinimumLeavesTheRestToTheOthers() {
        assertWidths(widths([badge, wide, glyph], in: 98), [32, 40, 18])
    }

    func testButtonsLeaveFromTheRight() {
        assertWidths(widths([badge, wide, glyph], in: 88), [33.6, 50.4])
        assertWidths(widths([badge, wide, glyph], in: 50), [50])
        assertWidths(widths([badge, wide, glyph], in: 20), [])
        assertWidths(widths([], in: 20), [])
    }

    private func assertWidths(_ got: [CGFloat], _ expected: [CGFloat], accuracy: CGFloat = 0.01,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(got.count == expected.count && zip(got, expected).allSatisfy { abs($0 - $1) <= accuracy },
                      "\(got)", file: file, line: line)
    }

    func testAButtonWithoutRoomIsHiddenAndComesBack() {
        let word = ToolBadgeButton(title: "Unlock FD"), other = NSButton(), last = NSButton()
        let row = ToolButtonRow([word, other, last], spacing: 4)
        row.setShown(other, false)
        func lay(_ width: CGFloat) {
            row.frame = NSRect(x: 0, y: 0, width: width, height: 18)
            row.layout()
        }
        lay(200)
        XCTAssertEqual([word, other, last].map(\.isHidden), [false, true, false])
        XCTAssertEqual(last.frame.maxX, 200)
        lay(40)
        XCTAssertEqual([word, other, last].map(\.isHidden), [false, true, true])
        XCTAssertLessThanOrEqual(word.frame.width, 40)
        lay(200)
        XCTAssertEqual([word, other, last].map(\.isHidden), [false, true, false])
        XCTAssertEqual(word.frame.width, word.intrinsicContentSize.width)
    }
}
