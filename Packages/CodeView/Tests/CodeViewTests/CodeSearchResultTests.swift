import AppKit
@testable import CodeView
import Find
import XCTest

/// The Search tab's words without a window.
final class CodeSearchResultTests: XCTestCase {
    func testAMatchFarIntoALineIsBroughtForwardFromAWordsStart() {
        let line = String(repeating: "alpha ", count: 12) + "Target rest"
        let start = (line as NSString).range(of: "Target").location
        let hit = TextSearchHit(range: 0..<6, line: 0, lineText: line, rangeInLine: start..<(start + 6))
        let shown = CodeSearchResult.shownLine(of: hit)
        XCTAssertTrue(shown.text.hasPrefix("…alpha"), shown.text)
        XCTAssertEqual((shown.text as NSString).substring(with: NSRange(shown.match)), "Target")
    }

    func testANearMatchAndATabStayAsTheyAre() {
        let hit = TextSearchHit(range: 0..<3, line: 0, lineText: "•\tone two", rangeInLine: 2..<5)
        let shown = CodeSearchResult.shownLine(of: hit)
        XCTAssertEqual(shown.text, "• one two")
        XCTAssertEqual(shown.match, 2..<5)
    }

    /// A selected row's line is drawn in the selection's text colour, the
    /// match still bold; let go, it takes its own colours back.
    @MainActor
    func testASelectedLineIsDrawnInTheSelectionsColour() throws {
        let hit = TextSearchHit(range: 0..<3, line: 0, lineText: "one two", rangeInLine: 4..<7)
        let cell = CodeSearchHitCell()
        let text = NSTextField(labelWithString: "")
        cell.textField = text
        cell.line = CodeSearchPanel.line(of: hit)
        func colour(_ at: Int) -> NSColor? {
            text.attributedStringValue.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor
        }
        XCTAssertEqual(colour(0), CodeSearchPanel.hitText)
        cell.backgroundStyle = .emphasized
        XCTAssertEqual(colour(0), .alternateSelectedControlTextColor)
        XCTAssertEqual(colour(4), .alternateSelectedControlTextColor, "the match too")
        XCTAssertEqual(text.attributedStringValue.attribute(.font, at: 4, effectiveRange: nil) as? NSFont,
                       CodePaneView.navigatorBoldFont())
        cell.backgroundStyle = .normal
        XCTAssertEqual(colour(0), CodeSearchPanel.hitText)
        XCTAssertEqual(colour(4), .labelColor)

        let group = CodeNavigatorCell(identifier: NSUserInterfaceItemIdentifier("group"))
        group.line = NSAttributedString(string: "Fan", attributes: [.foregroundColor: NSColor.labelColor])
        group.backgroundStyle = .emphasized
        XCTAssertEqual(group.textField?.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil)
                       as? NSColor, .alternateSelectedControlTextColor, "a place's line too")
    }
}
