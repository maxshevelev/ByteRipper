import AppKit
import XCTest
@testable import CodeView

@MainActor
final class CodeCommentReflowTests: XCTestCase {
    private let c = """
        {
          x = 1;
          /* Step 2: in S5 (0x55) or G3 (0x66) on battery, that is ACIN_R (GPB0) low
             (GPIO_GPDRB bit 0 = 0), call FUN_ram_00020cbe(0x3C); what it does is not
             established. */
          y = 2; /* one line */
        }
        """

    func testAMultiLineCommentIsJoinedAndAOneLineCommentReadsAlike() {
        let text = c as NSString
        let plan = CodeCommentReflow.plan(text, comments: CodePaneView.commentRanges(in: text))
        XCTAssertEqual(plan.comments.count, 2, "the one-line comment reads alike")
        XCTAssertEqual(plan.comments.first?.textStart, text.range(of: "Step 2").location, "its lines start where its text does")
        XCTAssertEqual(plan.joined.count, 2, "both breaks inside it")
        let firstBreak = plan.joined.first!
        XCTAssertEqual(text.character(at: firstBreak), UInt16(UInt8(ascii: "\n")))
        XCTAssertEqual(plan.hidden.count, 10, "the two continuations' indents")
    }

    func testABlankLineStaysAParagraphBreakAndAStarGoesWithTheIndent() {
        let text = "/* first\n * second\n\n   third */" as NSString
        let plan = CodeCommentReflow.plan(text, comments: CodePaneView.commentRanges(in: text))
        XCTAssertEqual(Array(plan.joined), [8], "first and second join; the blank line breaks")
        XCTAssertEqual(Array(plan.hidden), [9, 10, 11, 20, 21, 22], "\" * \" before second, the indent before third")
        XCTAssertEqual(plan.comments.first?.paragraphs, [20], "third starts a paragraph")
    }

    /// Laid out, the comment is one paragraph that wraps to the view, and
    /// the text is the decompiler's.
    func testTheCommentWrapsToTheWidthAndTheTextIsUnchanged() throws {
        let text = c as NSString
        let reflow = CodeCommentReflowLayout()
        reflow.plan = CodeCommentReflow.plan(text, comments: CodePaneView.commentRanges(in: text))
        let storage = NSTextStorage(string: c, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)])
        let layout = NSLayoutManager()
        layout.delegate = reflow
        storage.addLayoutManager(layout)
        func lines(_ width: CGFloat) -> Int {
            let container = NSTextContainer(size: NSSize(width: width, height: 1e6))
            layout.addTextContainer(container)
            defer { layout.removeTextContainer(at: 0) }
            layout.ensureLayout(for: container)
            var count = 0, glyph = 0
            while glyph < layout.numberOfGlyphs {
                var range = NSRange()
                layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
                count += 1
                glyph = NSMaxRange(range)
            }
            return count
        }
        let wide = lines(3000), narrow = lines(300)
        XCTAssertEqual(wide, 5, "the three comment lines are one")
        XCTAssertGreaterThan(narrow, wide, "a narrow view wraps it")
        XCTAssertEqual(storage.string, c)
    }
}

@MainActor
final class CodeCommentReflowShownTests: XCTestCase {
    /// A plate as the decompiler prints it: its paragraphs stay paragraphs,
    /// and a copy reads as the comment is shown.
    func testAPlateKeepsItsParagraphsAndCopiesAsShown() {
        let text = "\n/* First line of a plate\n   goes on here.\n   \n   Second paragraph\n   ends. */\n\nvoid F(void)" as NSString
        let plan = CodeCommentReflow.plan(text, comments: CodePaneView.commentRanges(in: text))
        let shown = CodeCommentReflow.shown(text, range: NSRange(location: 0, length: text.length), plan: plan)
        XCTAssertEqual(shown, "\n/* First line of a plate goes on here.\n\nSecond paragraph ends. */\n\nvoid F(void)")
    }

    /// A comment after a definition longer than the code's width wrapped into
    /// a column one character wide (gEfiPeiStatusCodePpiGuid, 2026-12-20).
    func testACommentFarRightWrapsAsItsLineDoes() {
        XCTAssertTrue(CodePaneView.hangsComment(atColumn: 0))
        XCTAssertTrue(CodePaneView.hangsComment(atColumn: 70))
        XCTAssertFalse(CodePaneView.hangsComment(atColumn: 71))
        XCTAssertFalse(CodePaneView.hangsComment(atColumn: 140))
    }
}
