import AppKit
import AppPalette
import HelpUI
import Localization

/// A table in a tool-module's panel, drawn at the panel's size
/// (`ToolPanelFont`) rather than at one of AppKit's three fixed row styles.
///
/// Both firmware panels have one, and getting a table to follow a type size
/// takes three things AppKit does not do by itself:
///
/// - `rowSizeStyle` has to be `.custom`, or the row height is one of the fixed
///   numbers behind `.small`/`.medium`/`.large` and text past about 12 points
///   is clipped by it.
/// - A column's header draws with its own font, which is not the cell's.
/// - A header view keeps whatever height it was given when the scroll view
///   tiled it, and re-tiling hands it that same height again — so a taller
///   header needs a view that insists on its height rather than a one-off
///   `frame` assignment (measured: the assignment is undone by the next tile).
@MainActor public enum ToolPanelTable {
    /// A header that keeps the height the panel asks for.
    public final class HeaderView: NSTableHeaderView {
        /// What the header is tall, whatever the scroll view tiles it to.
        public var preferredHeight: CGFloat = ToolPanelFont.headerHeight {
            didSet {
                guard preferredHeight != oldValue else { return }
                frame = frame
                enclosingScrollView?.tile()
                needsDisplay = true
            }
        }

        override public var frame: NSRect {
            get { super.frame }
            set {
                var height = newValue
                height.size.height = preferredHeight
                super.frame = height
            }
        }
    }

    /// Multiplies every column's width by `ratio` — how a table follows a
    /// zoom without forgetting a width the user set.
    ///
    /// Scaled from the width the column *has*, not recomputed from the width
    /// the panel was laid out with: a column the user dragged wider keeps
    /// being the wider one, and one nobody has touched lands where the design
    /// put it.
    ///
    /// The floor a column gives way to moves with it: a column resized with
    /// its table would otherwise be squeezed straight back to a floor set for
    /// text at the old size — eight hex digits at 20 points do not fit where
    /// they fit at 13. Raised after the width and lowered before it, so neither
    /// step clamps the other.
    public static func scaleColumnWidths(of table: NSTableView, by ratio: CGFloat) {
        guard ratio > 0, ratio != 1 else { return }
        // One pass over the rows for all the columns, not one per column.
        table.beginUpdates()
        defer { table.endUpdates() }
        for column in table.tableColumns {
            let width = (column.width * ratio).rounded()
            let minWidth = (column.minWidth * ratio).rounded()
            if ratio > 1 {
                column.width = width
                column.minWidth = minWidth
            } else {
                column.minWidth = minWidth
                column.width = width
            }
        }
    }

    // MARK: - Cells

    /// The tag a cell's marker wears, so a recycled cell can find the icon it
    /// was given and restyle or hide it per row. A view, not a pointer to
    /// remember: cells come back out of the pool without their state.
    public static let markerTag = 6_001

    /// A cell for a view-based table drawn at the panel's size: one line of
    /// text, cut short at the end, optionally with icons at the leading edge —
    /// a problem slot for the column that marks a bad row, and a
    /// marker slot ahead of it for a row's second verdict.
    ///
    /// One factory for both firmware panels — the cell is the same shape in
    /// each — and the caller sets the font it wants per row afterwards, since
    /// a column of numbers reads in monospaced digits and a column of words
    /// does not. Only the FIT panel's Type column asks for the marker slot;
    /// every other cell, the UEFI panel's included, is what it always was.
    ///
    /// The text never wraps. A field free to take a second line is a field
    /// taller than its row, and a view does not clip its drawing: the second
    /// line lands on the rows above and below (measured, in the UEFI tree —
    /// half a GUID over its neighbour's name, the disclosure arrow buried).
    ///
    /// `badges` adds the two leading role-badge slots of `Design/ROW_MARKS.md`,
    /// after the warning and against the text, and the code badge after the
    /// text (`Design/CODE_PANEL_PLAN.md`).
    public static func makeCell(
        identifier: NSUserInterfaceItemIdentifier,
        warning: Bool = false,
        marker: Bool = false,
        badges: Bool = false
    ) -> NSTableCellView {
        let cell = ToolPanelCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.font = ToolPanelFont.body()
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isBordered = false
        field.drawsBackground = false
        // The column's width wins over the text's: a value wider than the
        // column is cut short rather than pushing the cell wider.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.textField = field

        let content: NSView
        if warning || marker || badges {
            var leading: [NSView] = []
            if marker {
                // Ahead of the warning: a row's "latest" verdict is what the
                // user is reading the column for, and the warning is the older,
                // sadder mark.
                let mark = makeMarker()
                leading.append(mark)
            }
            if warning {
                let triangle = makeWarning()
                cell.imageView = triangle
                leading.append(triangle)
            }
            if badges {
                // Against the text: a badge describes the thing the text names.
                leading += badgeTags.map(makeBadge)
            }
            let row: NSStackView
            if badges {
                let codeBadge = makeBadge(tag: codeBadgeTag)
                for anchor in [codeBadge.widthAnchor, codeBadge.heightAnchor] {
                    let constraint = anchor.constraint(equalToConstant: 0)
                    constraint.identifier = codeBadgeSizeID
                    constraint.isActive = true
                }
                // An empty view that takes the slack so the code badge stands
                // immediately after the name rather than at the column's edge.
                // The field hugs its text (unlike the leading-only layout,
                // where it took all the room); it still compresses before the
                // icons.
                let spacer = NSView()
                spacer.translatesAutoresizingMaskIntoConstraints = false
                spacer.setContentHuggingPriority(.init(1), for: .horizontal)
                spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                codeBadge.setContentHuggingPriority(.required, for: .horizontal)
                let origin = ToolPanelOriginBadge()
                origin.isHidden = true
                let info = ToolPanelModuleInfoButton()
                row = NSStackView(views: leading + [field, codeBadge, origin, info, spacer])
                field.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            } else {
                row = NSStackView(views: leading + [field])
                field.setContentHuggingPriority(.init(1), for: .horizontal)
            }
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 4
            // Packed against the leading edge with the text taking the rest:
            // the stack is as wide as the column, and one that hands its slack
            // to its views instead reads as a right-aligned column (measured —
            // the triangle and the name sat against the column's right edge).
            row.distribution = .fill
            for icon in leading {
                icon.setContentHuggingPriority(.required, for: .horizontal)
            }
            row.setHuggingPriority(.defaultLow, for: .horizontal)
            content = row
        } else {
            content = field
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        // The trailing edge gives way, below the icons' compression resistance.
        // The text is cut short to any width (it resists at `.defaultLow`), but
        // the icons ahead of it and the spacing between them are not, and a
        // column dragged narrower than they are — down to a few points — would
        // otherwise be a required pair AppKit breaks the stack's own spacing to
        // meet, or an edge strong enough to crush the icons. Below that width
        // the row runs past the cell's edge, where the column clips it.
        let trailing = content.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2)
        trailing.priority = .defaultHigh - 1
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            trailing,
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    /// Shows or hides `cell`'s warning and sizes it at the panel's size, with
    /// `explanation` as what the pointer reads on it.
    ///
    /// Set per row, never once when the cell is made: cells are recycled, and
    /// one that kept its triangle would wear it on a row that is fine.
    public static func setWarning(
        _ shown: Bool, on cell: NSTableCellView, explanation: String? = nil
    ) {
        setProblem(shown ? .error(explanation.map { [$0] } ?? []) : nil, on: cell)
    }

    /// Shows `problem` in `cell`'s warning slot — the red octagon for an error,
    /// the orange circle for a caution — with every line of it as what the
    /// pointer reads, or hides the slot for nil.
    public static func setProblem(_ problem: ToolRowMarks.Problem?, on cell: NSTableCellView) {
        guard let icon = cell.imageView else { return }
        // A hidden arranged view is detached from the stack, so a clean row's
        // text starts where it would with no warning at all rather than an
        // icon's width in.
        guard let problem else {
            icon.isHidden = true
            ControlHelp.describe(icon, nil)
            return
        }
        let mark: ToolRowMark = problem.isError ? .error : .caution
        icon.image = NSImage(
            systemSymbolName: mark.symbol ?? "",
            accessibilityDescription: problem.isError ? "Invalid" : "Caution"
        )
        icon.image?.isTemplate = true
        icon.contentTintColor = mark.tint
        icon.symbolConfiguration = .init(pointSize: ToolPanelFont.size, weight: .regular)
        ControlHelp.describe(icon, problem.lines.isEmpty ? nil : problem.lines.joined(separator: "\n"))
        icon.isHidden = false
    }

    /// The tags the two role-badge slots wear, leading first.
    public static let badgeTags = [6_002, 6_003]

    /// The badge after the name: the code-analysis mark, which belongs to the
    /// module the name denotes rather than to the leading run of storage marks.
    public static let codeBadgeTag = 6_004
    /// The module's origin, after the code badge (`ToolPanelOriginBadge`).
    public static let codeOriginTag = 6_005
    /// The (i) after the origin that shows the module's summary
    /// (`ToolPanelModuleInfoButton`).
    public static let codeInfoTag = 6_006
    /// The readiness circle's size: four fifths of the panel's text.
    static var codeBadgePointSize: CGFloat { (ToolPanelFont.size * 0.8).rounded() }
    private static let codeBadgeSizeID = "ToolPanelTable.codeBadgeSize"

    /// Draws `roles` into `cell`'s badge slots, hiding the slots it does not
    /// need. Set per row, like the warning: cells are recycled. The code badge
    /// is the one role drawn after the text.
    public static func setBadges(_ roles: [ToolRowMarks.Role], on cell: NSTableCellView) {
        let leadingRoles = roles.filter { !$0.isCode }
        for (index, tag) in badgeTags.enumerated() {
            guard let badge = cell.viewWithTag(tag) as? NSImageView else { continue }
            guard index < leadingRoles.count else {
                badge.isHidden = true
                badge.image = nil
                ControlHelp.describe(badge, nil)
                continue
            }
            let role = leadingRoles[index]
            badge.image = NSImage(systemSymbolName: role.mark.symbol ?? "",
                                  accessibilityDescription: role.toolTip)
            badge.image?.isTemplate = true
            badge.contentTintColor = role.mark.tint
            badge.symbolConfiguration = .init(pointSize: ToolPanelFont.size, weight: .regular)
            ControlHelp.describe(badge, role.toolTip)
            badge.isHidden = false
        }
        setCodeBadge(roles.first(where: \.isCode), on: cell)
        // The (i) after the circle is drawn at the circle's size.
        (cell.viewWithTag(codeInfoTag) as? ToolPanelInfoButton)?.followZoom()
    }

    private static func setCodeBadge(_ role: ToolRowMarks.Role?, on cell: NSTableCellView) {
        guard let badge = cell.viewWithTag(codeBadgeTag) as? NSImageView else { return }
        // With the readiness circle switched off a module's row wears no code
        // mark: only its image does (`codeBadgeSymbol`).
        guard let role, let symbol = role.codeBadgeSymbol else {
            badge.isHidden = true
            badge.image = nil
            ControlHelp.describe(badge, nil)
            return
        }
        let mark = ToolRowMark.codeAnalysis
        let toolTip = role.toolTip
        // A dot beside the name rather than a glyph of the text's size: the
        // circle says how far a review got, and at full size it outweighed
        // the name it belongs to.
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: codeBadgePointSize, weight: .regular))
        image?.isTemplate = true
        badge.image = image
        badge.contentTintColor = mark.tint
        // NSImageView's intrinsic size does not match a configured symbol's
        // picture: the view is sized from the image itself.
        let size = image?.size ?? .zero
        for constraint in badge.constraints where constraint.identifier == codeBadgeSizeID {
            constraint.constant = constraint.firstAttribute == .width ? size.width : size.height
        }
        ControlHelp.describe(badge, toolTip)
        badge.isHidden = false
    }

    /// Everything a row's marks put in its named cell: the problem, the badges,
    /// and the background and rail in words as the cell's tooltip. The paint
    /// itself is the row view's (`ToolPanelRowView`).
    public static func dress(_ cell: NSTableCellView, with marks: ToolRowMarks) {
        setProblem(marks.problem, on: cell)
        setBadges(marks.roles, on: cell)
        (cell.viewWithTag(codeOriginTag) as? ToolPanelOriginBadge)?.show(marks.origin)
        (cell.viewWithTag(codeInfoTag) as? ToolPanelModuleInfoButton)?.isHidden = !marks.moduleInfo
        ControlHelp.describe(cell, marks.summary)
    }

    private static func makeBadge(tag: Int) -> NSImageView {
        let badge = ToolPanelIconView()
        badge.tag = tag
        badge.isHidden = true
        badge.imageScaling = .scaleProportionallyUpOrDown
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        badge.translatesAutoresizingMaskIntoConstraints = false
        return badge
    }

    /// The warning a flagged row wears: a red octagon in an image view of its
    /// own.
    ///
    /// A view, not an `NSTextAttachment` inside the text — an attachment is
    /// laid out as a glyph, and a glyph taller than the line makes the field
    /// re-wrap and spill out of its row (measured: the name broke across two
    /// lines and the triangle drew above the text as a red stub).
    ///
    /// The filled octagon: this marks a value that is *wrong* — a checksum that
    /// does not check out — rather than something to look at twice, and the
    /// octagon is the shape the app gives an error. A verdict — a
    /// microcode the catalogue has a newer revision for — has shapes of its
    /// own (`ToolRowMark`), none of them with an exclamation mark.
    private static func makeWarning() -> NSImageView {
        let warning = ToolPanelIconView()
        let symbol = NSImage(
            systemSymbolName: ToolRowMark.error.symbol ?? "",
            accessibilityDescription: L("Invalid")
        )
        symbol?.isTemplate = true
        warning.image = symbol
        warning.contentTintColor = ToolRowMark.error.tint
        warning.imageScaling = .scaleProportionallyUpOrDown
        warning.setContentCompressionResistancePriority(.required, for: .horizontal)
        warning.translatesAutoresizingMaskIntoConstraints = false
        return warning
    }

    /// Draws `cell`'s marker as `symbol` in `tint` — or hides it when `symbol`
    /// is nil — with `toolTip` as what the pointer reads on it.
    ///
    /// The marker is a second, leading icon the FIT Type column uses for a
    /// row's "latest" verdict. It is one per cell — green where the installed
    /// revision is the newest the catalogue lists, orange where the catalogue
    /// has a newer one, and hidden entirely (`.notRated`) where there is no
    /// basis for a verdict. The shared package cannot know what those verdicts
    /// mean, so it takes the glyph the caller chose and says nothing about it.
    ///
    /// Set per row, like `setWarning`; a recycled cell would otherwise wear
    /// whatever row it last dressed. A nil symbol is how a row with no verdict
    /// is dressed, and the colour that was there before does not linger: the
    /// marker comes back hidden and colourless.
    public static func setMarker(
        symbol: String?,
        tint: NSColor? = nil,
        toolTip: String? = nil,
        on cell: NSTableCellView
    ) {
        guard let marker = cell.viewWithTag(markerTag) as? NSImageView else { return }
        guard let symbol, let tint else {
            marker.isHidden = true
            marker.image = nil
            ControlHelp.describe(marker, nil)
            return
        }
        marker.isHidden = false
        marker.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: toolTip
        )
        marker.image?.isTemplate = true
        marker.contentTintColor = tint
        marker.symbolConfiguration = .init(
            pointSize: ToolPanelFont.size, weight: .regular
        )
        ControlHelp.describe(marker, toolTip)
    }

    /// Draws `cell`'s marker as a verdict of the shared catalogue — its symbol
    /// and tint, the ones the legend shows — or hides it for nil.
    public static func setVerdict(_ verdict: ToolRowMark?, toolTip: String? = nil,
                                  on cell: NSTableCellView) {
        guard let verdict, verdict.channel == .verdict else {
            setMarker(symbol: nil, on: cell)
            return
        }
        setMarker(symbol: verdict.symbol, tint: verdict.tint, toolTip: toolTip, on: cell)
    }

    /// The blank slot the marker is drawn into, hidden until a row earns it.
    /// Tagged so `setMarker` can find it on a cell come back out of the pool.
    private static func makeMarker() -> NSImageView {
        let marker = ToolPanelIconView()
        marker.tag = markerTag
        marker.isHidden = true
        marker.imageScaling = .scaleProportionallyUpOrDown
        marker.setContentCompressionResistancePriority(.required, for: .horizontal)
        marker.translatesAutoresizingMaskIntoConstraints = false
        return marker
    }

    /// Draws `table` at the panel's size: the row height, the header's height
    /// and the font its labels are drawn with. Called once the columns exist,
    /// and again whenever the zoom moves.
    ///
    /// A cell's own font is the panel's business — it knows which columns hold
    /// numbers — and this deliberately does not touch it.
    public static func apply(to table: NSTableView) {
        table.rowSizeStyle = .custom
        table.rowHeight = ToolPanelFont.rowHeight

        // The label goes in as an attributed string, not as a font on the
        // header cell: a header cell draws its title with the size the table's
        // style hands it and ignores `font` outright (measured — the labels
        // stayed at 13 while the rows grew to 20).
        let headerFont = ToolPanelFont.body()
        for column in table.tableColumns {
            column.headerCell.font = headerFont
            column.headerCell.attributedStringValue = NSAttributedString(
                string: column.title,
                attributes: [
                    .font: headerFont,
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
        }

        // A table with no header (the FIT panel's problem list) is left with
        // none: a header is a column's label, not a consequence of the size.
        guard table.headerView != nil else { return }
        let header = table.headerView as? HeaderView ?? {
            let replacement = HeaderView()
            table.headerView = replacement
            return replacement
        }()
        header.preferredHeight = ToolPanelFont.headerHeight
    }
}
