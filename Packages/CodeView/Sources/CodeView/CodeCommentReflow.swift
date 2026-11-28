import AppKit

/// A comment of the C that runs over several lines, read as one paragraph:
/// the decompiler breaks a long `/* … */` at its own width, and the C shows
/// it as running text in the reader's font, as wide as the code and no wider
/// than the view, its lines starting where `/*` starts.
///
/// The text itself is never changed: a line break inside the comment is laid
/// out as a space and the indent after it takes no room. So every offset —
/// a link, a find match, the line an instruction maps to, what ⌘C copies —
/// is the decompiler's own.
enum CodeCommentReflow {
    /// What the layout does with a comment's characters.
    struct Plan: Equatable {
        /// Line breaks laid out as a space.
        var joined = IndexSet()
        /// The indent after a joined break: no room at all.
        var hidden = IndexSet()
        /// Each reflowed comment: its range, where its text starts after
        /// `/*`, and where each later paragraph — after a blank line — starts.
        /// Every line of it starts where the text of the first one does.
        var comments: [Comment] = []

        struct Comment: Equatable {
            var range: NSRange
            var textStart: Int
            var paragraphs: [Int]
        }
    }

    /// `range` of `text` as it is shown: a joined break a space, a hidden
    /// indent nothing.
    static func shown(_ text: NSString, range: NSRange, plan: Plan) -> String {
        guard !plan.joined.isEmpty else { return text.substring(with: range) }
        var units: [unichar] = []
        units.reserveCapacity(range.length)
        for index in range.location..<NSMaxRange(range) where !plan.hidden.contains(index) {
            units.append(plan.joined.contains(index) ? 0x20 : text.character(at: index))
        }
        return String(utf16CodeUnits: units, count: units.count)
    }

    /// The comments of `text` that span more than one line, from `ranges` —
    /// the C's comments in order. A blank line inside a comment stays a
    /// paragraph break, and a continuation's leading `*` goes with its
    /// indent.
    static func plan(_ text: NSString, comments ranges: [NSRange]) -> Plan {
        let newline = UInt16(UInt8(ascii: "\n")), space = UInt16(UInt8(ascii: " "))
        let star = UInt16(UInt8(ascii: "*")), slash = UInt16(UInt8(ascii: "/"))
        let tab = UInt16(UInt8(ascii: "\t"))
        var plan = Plan()
        for range in ranges where text.length >= NSMaxRange(range) {
            guard text.character(at: range.location) == slash, range.length > 2,
                  text.character(at: range.location + 1) == star,
                  text.range(of: "\n", range: range).location != NSNotFound else { continue }
            let end = NSMaxRange(range)
            // A continuation line: its indent, and where its words start.
            func words(after index: Int) -> Int {
                var at = index + 1
                while at < end, text.character(at: at) == space { at += 1 }
                if at + 1 < end, text.character(at: at) == star, text.character(at: at + 1) != slash {
                    at += 1
                    while at < end, text.character(at: at) == space { at += 1 }
                }
                return at
            }
            var textStart = range.location + 2
            while textStart < end, [space, tab].contains(text.character(at: textStart)) { textStart += 1 }
            var paragraphs: [Int] = []
            var index = range.location
            var previousBlank = false
            while index < end {
                if text.character(at: index) == newline {
                    let next = words(after: index)
                    let blank = next < end && text.character(at: next) == newline
                    // The indent goes either way: a continuation joins its
                    // line, and a paragraph after a blank line starts where
                    // the first line's text does, without a first-line indent.
                    if next > index + 1 { plan.hidden.insert(integersIn: (index + 1)..<next) }
                    if !blank && !previousBlank {
                        plan.joined.insert(index)
                    } else if !blank {
                        paragraphs.append(index + 1)
                    }
                    previousBlank = blank
                }
                index += 1
            }
            plan.comments.append(.init(range: range, textStart: textStart, paragraphs: paragraphs))
        }
        return plan
    }
}

/// The layout side of `CodeCommentReflow`: the C's layout manager asks it
/// how to lay out a joined break and a hidden indent.
final class CodeCommentReflowLayout: NSObject, NSLayoutManagerDelegate {
    var plan = CodeCommentReflow.Plan()
    /// The width of a space in the comments' font: a joined break's room.
    var spaceWidth: CGFloat = 4

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        plan.joined.contains(charIndex) ? .whitespace : action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment proposedRect: NSRect,
                       glyphPosition: NSPoint, characterIndex charIndex: Int) -> NSRect {
        NSRect(x: 0, y: 0, width: plan.joined.contains(charIndex) ? spaceWidth : 0, height: 0)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>, font aFont: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        guard !plan.hidden.isEmpty else { return 0 }
        var properties = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
        var changed = false
        for index in 0..<glyphRange.length where plan.hidden.contains(charIndexes[index]) {
            properties[index] = .null
            changed = true
        }
        guard changed else { return 0 }
        properties.withUnsafeBufferPointer { buffer in
            layoutManager.setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: charIndexes,
                                    font: aFont, forGlyphRange: glyphRange)
        }
        return glyphRange.length
    }
}
