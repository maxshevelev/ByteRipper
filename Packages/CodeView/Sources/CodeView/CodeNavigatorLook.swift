import AppKit

/// The code navigator's look, for a list outside the code pane that is to
/// read as the same navigator: the Analysis Server tab's catalogue. One list
/// style, one font, one row height and the same marks, so the two lists
/// cannot drift apart.
@MainActor
public enum CodeNavigatorLook {
    /// What a catalogue row stands for, and so which mark it carries.
    public enum Mark: Sendable {
        /// A board: the hardware a firmware is built for.
        case board
        /// A firmware of a board: a UEFI image, or an EC's.
        case firmware(isEC: Bool)
        /// What is not tied to a board yet: the navigator's "no group".
        case unknown
    }

    /// The navigator's font.
    public static var font: NSFont { CodePaneView.navigatorFont() }

    /// The navigator's row height, for its font.
    public static var rowHeight: CGFloat { CodePaneView.navigatorRowHeight }

    /// Dresses an outline as the navigator's lists are (`CodeNavigatorCell.dress`):
    /// the inset list with the system's rounded selection, the navigator's
    /// rows with no gaps between them — so the selection is the same band —
    /// and no background of its own: the navigator stands on the window's.
    ///
    /// Two things differ, because this outline keeps AppKit's own disclosure
    /// triangles where the navigator's cells draw theirs: a level is indented
    /// by the outline, and the one column stays the width of the list rather
    /// than growing to the widest row a branch opens — there is no sideways
    /// scroll, a long name is cut short instead.
    public static func dress(_ outline: NSOutlineView, in scroll: NSScrollView) {
        // The navigator's lists have no header, and its dress takes one
        // away; a list given the navigator's own header keeps it.
        let header = outline.headerView as? CodeNavigatorHeader
        CodeNavigatorCell.dress(outline)
        if let header { outline.headerView = header }
        outline.indentationPerLevel = indentation
        outline.autoresizesOutlineColumn = false
        outline.tableColumns.first?.resizingMask = .autoresizingMask
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        header?.zoomChanged()
    }

    /// The navigator's own column header — its font, height and colours —
    /// for a list that names its column. `dress` keeps it at the zoom's size.
    public static func header() -> NSTableHeaderView { CodeNavigatorHeader() }

    /// A level's step: AppKit's own, as the UEFI tree — the other inset
    /// outline with AppKit's triangles — has it.
    static let indentation: CGFloat = NSOutlineView().indentationPerLevel

    /// A row's mark at the navigator's size; `selected` is the mark on a
    /// selected row, on its light plate.
    public static func image(_ mark: Mark, selected: Bool = false) -> NSImage {
        let (glyph, color) = parts(mark)
        return CodeNavigatorIcon.image(glyph, color: color, side: side, inverted: selected)
    }

    /// The side of a mark's square, for the navigator's font.
    public static var side: CGFloat { CodeNavigatorIcon.side(forFontSize: font.pointSize) }

    /// A printed circuit board's green solder mask: one colour in light and
    /// dark, as the board itself is.
    static let solderMask = NSColor(srgbRed: 0.05, green: 0.36, blue: 0.20, alpha: 1)

    static func parts(_ mark: Mark) -> (CodeNavigatorIcon.Glyph, NSColor) {
        switch mark {
        // The chip on the board, on the dark green of a board's solder mask.
        case .board: (.symbol("memorychip"), solderMask)
        // A firmware names its profile as a library's badge names the
        // library: the frame says what kind of image the version is of.
        case .firmware(let isEC): (.badge(isEC ? "EC" : "UEFI"), isEC ? .systemBrown : .systemBlue)
        case .unknown: (CodeNavigatorIcon.other.glyph, CodeNavigatorIcon.other.color)
        }
    }
}
