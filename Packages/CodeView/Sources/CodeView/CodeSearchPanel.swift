import AppKit
import Find
import HelpUI
import Localization
import ToolModuleKit

/// The navigator's Search tab (#41), laid out as Xcode's Find navigator: the
/// app's query controls across the top, the places to look in under them, a line between
/// rules saying what was found, and the occurrences as a tree — a function or
/// the description, and under it the lines that hold the pattern.
///
/// It shows what it is given and says what is chosen; the search itself is
/// the pane's.
/// Where the Search tab looks: the module description, the code outside
/// its comments, the comments in the code.
public struct CodeSearchPlaces: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let description = CodeSearchPlaces(rawValue: 1)
    public static let code = CodeSearchPlaces(rawValue: 2)
    public static let comments = CodeSearchPlaces(rawValue: 4)
    public static let all: CodeSearchPlaces = [.description, .code, .comments]
}

final class CodeSearchPanel: CodeNavigatorTreePanel {
    /// What a group of occurrences is in.
    enum Target: Hashable, Sendable {
        /// A function's C, by its place in the artifact.
        case function(Int)
        /// The module description, as the pane shows it.
        case description
        /// A node's C — a type, a constant, the variables — by its place in
        /// the nodes.
        case node(Int)
    }

    /// What the usages of a thing are grouped by first: where it is
    /// defined, who calls it, who writes it, who reads it, who uses it.
    final class CategoryItem: CodeNavigatorTreeNode {
        let title: String
        let children: [GroupItem]
        init(title: String, groups: [GroupItem]) {
            self.title = title
            children = groups
        }
        var treeChildren: [AnyObject] { children }
    }

    /// A function or the description with matches: a row of the first level.
    final class GroupItem: CodeNavigatorTreeNode {
        let target: Target
        let name: String
        /// Grey after the name: "Description" after the module's name; a
        /// function has none — its address says nothing about its C.
        let detail: String
        /// The mark the Functions list draws for a function
        /// (`CodeNavigatorCell`); nil for the description, which has a book.
        let mark: String?
        /// A mark inside the name, before it: the description's module wears
        /// its origin, as the navigator's head draws it.
        let nameMark: NSImage?
        /// Grey before the name: the review's group the function or the node
        /// is in — `Fan ›` — as the code's header writes it.
        let group: String?
        let children: [HitItem]
        init(target: Target, name: String, detail: String = "", mark: String? = nil,
             nameMark: NSImage? = nil, group: String? = nil, hits: [TextSearchHit]) {
            self.target = target
            self.name = name
            self.group = group
            self.detail = detail
            self.mark = mark
            self.nameMark = nameMark
            children = hits.map { HitItem(target: target, hit: $0) }
        }
        var treeChildren: [AnyObject] { children }
    }

    /// One occurrence: a row of the second level.
    final class HitItem {
        let target: Target
        let hit: TextSearchHit
        init(target: Target, hit: TextSearchHit) {
            self.target = target
            self.hit = hit
        }
    }

    /// Where the app puts its query controls.
    let querySlot = NSView()
    /// The usages shown in place of a search: a `Usages:` badge and the
    /// thing's name, and the button that gives the search back.
    let usageBadge = PartBadgeView(text: "")
    let usageName = NSTextField(labelWithString: "")
    let usageCancel = NSButton()
    private let usageRow = NSStackView()
    /// The usages were let go of: the search comes back.
    var onUsagesCancelled: (() -> Void)?
    /// Whether usages stand in place of a search.
    private(set) var showsUsages = false
    let descriptionBox = NSButton(checkboxWithTitle: L("In Description"), target: nil, action: nil)
    let codeBox = NSButton(checkboxWithTitle: L("In Code"), target: nil, action: nil)
    let commentsBox = NSButton(checkboxWithTitle: L("In Comments"), target: nil, action: nil)
    private let placesRow = NSStackView()
    let summaryLabel = NSTextField(labelWithString: "")
    private(set) var items: [GroupItem] = [] {
        didSet { roots = items }
    }

    /// A row was chosen: what it is in, and the occurrence when it is one.
    var onChoose: ((_ target: Target, _ hit: TextSearchHit?) -> Void)?
    /// The reader ticked or cleared a place to look in.
    var onPlacesChanged: ((CodeSearchPlaces) -> Void)?

    /// Where the tab looks: the boxes ticked.
    var places: CodeSearchPlaces {
        get {
            var places: CodeSearchPlaces = []
            if descriptionBox.state == .on { places.insert(.description) }
            if codeBox.state == .on { places.insert(.code) }
            if commentsBox.state == .on { places.insert(.comments) }
            return places
        }
        set {
            descriptionBox.state = newValue.contains(.description) ? .on : .off
            codeBox.state = newValue.contains(.code) ? .on : .off
            commentsBox.state = newValue.contains(.comments) ? .on : .off
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func rule() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func build() {
        querySlot.translatesAutoresizingMaskIntoConstraints = false
        buildUsageRow()

        // help: panel.code.search-all
        // The places to look in, each a box of its own: any of them, all of
        // them, ticked by default.
        for box in [descriptionBox, codeBox, commentsBox] {
            box.controlSize = .small
            box.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            box.state = .on
            box.target = self
            box.action = #selector(placesChosen)
            placesRow.addArrangedSubview(box)
        }
        ControlHelp.describe(descriptionBox, name: L("In Description"),
                             tooltip: L("Search the module description"))
        ControlHelp.describe(codeBox, name: L("In Code"),
                             tooltip: L("Search the C of functions, types, tables and variables, outside its comments"))
        ControlHelp.describe(commentsBox, name: L("In Comments"),
                             tooltip: L("Search the comments in the C of functions, types, tables and variables"))
        placesRow.orientation = .horizontal
        placesRow.spacing = 10
        placesRow.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.alignment = .center
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.init(240), for: .horizontal)

        setUpOutline(column: "occurrence")
        let scroll = outlineScroll

        let above = rule()
        let below = rule()
        for view in [querySlot, placesRow, above, summaryLabel, below, scroll] { addSubview(view) }
        NSLayoutConstraint.activate([
            querySlot.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            querySlot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            querySlot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            placesRow.topAnchor.constraint(equalTo: querySlot.bottomAnchor, constant: 5),
            placesRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            placesRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            above.topAnchor.constraint(equalTo: placesRow.bottomAnchor, constant: 5),
            above.leadingAnchor.constraint(equalTo: leadingAnchor),
            above.trailingAnchor.constraint(equalTo: trailingAnchor),
            summaryLabel.topAnchor.constraint(equalTo: above.bottomAnchor, constant: 5),
            summaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            below.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 5),
            below.leadingAnchor.constraint(equalTo: leadingAnchor),
            below.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: below.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func buildUsageRow() {
        usageBadge.text = L("Usages:")
        usageBadge.setContentHuggingPriority(.required, for: .horizontal)
        usageBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        usageName.font = CodePaneView.navigatorBoldFont()
        usageName.lineBreakMode = .byTruncatingTail
        usageName.isSelectable = true
        usageName.setContentHuggingPriority(.defaultLow, for: .horizontal)
        usageName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        usageCancel.bezelStyle = .inline
        usageCancel.isBordered = false
        usageCancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
        usageCancel.contentTintColor = .secondaryLabelColor
        usageCancel.target = self
        usageCancel.action = #selector(cancelUsages)
        usageCancel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        ControlHelp.describe(usageCancel, name: L("Back to Search"),
                             tooltip: L("Stops showing usages and gives the text search back"))
        usageRow.orientation = .horizontal
        usageRow.alignment = .centerY
        usageRow.spacing = 4
        usageRow.addArrangedSubview(usageBadge)
        usageRow.addArrangedSubview(usageName)
        // The name takes the room between: the button stands at the edge,
        // where the search field's clear button is.
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        usageRow.addArrangedSubview(spacer)
        usageRow.addArrangedSubview(usageCancel)
        usageRow.isHidden = true
        usageRow.translatesAutoresizingMaskIntoConstraints = false
        querySlot.addSubview(usageRow)
        NSLayoutConstraint.activate([
            usageRow.topAnchor.constraint(equalTo: querySlot.topAnchor),
            usageRow.bottomAnchor.constraint(lessThanOrEqualTo: querySlot.bottomAnchor),
            usageRow.centerYAnchor.constraint(equalTo: querySlot.centerYAnchor),
            usageRow.leadingAnchor.constraint(equalTo: querySlot.leadingAnchor),
            usageRow.trailingAnchor.constraint(equalTo: querySlot.trailingAnchor)
        ])
    }

    /// The cross: the search controls come back with the keyboard in the
    /// query's field, ready for a search of the module.
    @objc private func cancelUsages() {
        endUsages()
        onUsagesCancelled?()
        focusQuery()
    }

    /// The search controls back in place of the usages.
    func endUsages() {
        guard showsUsages else { return }
        showsUsages = false
        usageRow.isHidden = true
        queryView?.isHidden = false
        placesRow.isHidden = false
        clear()
    }

    /// The keyboard in the query's field, ready for a pattern: the first
    /// field of the app's controls that takes typing. Nothing while the
    /// usages stand in place of the controls.
    func focusQuery() {
        guard !showsUsages, let queryView, let window else { return }
        func field(in view: NSView) -> NSTextField? {
            if let text = view as? NSTextField, text.isEditable, text.acceptsFirstResponder, !text.isHiddenOrHasHiddenAncestor { return text }
            for subview in view.subviews { if let found = field(in: subview) { return found } }
            return nil
        }
        if let field = field(in: queryView) { window.makeFirstResponder(field) }
    }

    @objc private func placesChosen() {
        onPlacesChanged?(places)
    }

    /// The app's controls, laid across the top.
    var queryView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let queryView else { return }
            queryView.translatesAutoresizingMaskIntoConstraints = false
            querySlot.addSubview(queryView)
            NSLayoutConstraint.activate([
                queryView.topAnchor.constraint(equalTo: querySlot.topAnchor),
                queryView.bottomAnchor.constraint(equalTo: querySlot.bottomAnchor),
                queryView.leadingAnchor.constraint(equalTo: querySlot.leadingAnchor),
                queryView.trailingAnchor.constraint(equalTo: querySlot.trailingAnchor)
            ])
        }
    }

    // MARK: - What is shown

    /// Shows the usages of `name` in place of a search: the badge and name in the
    /// field, the categories with their places under it.
    func show(usagesOf name: String, categories: [CategoryItem]) {
        showsUsages = true
        queryView?.isHidden = true
        placesRow.isHidden = true
        usageRow.isHidden = false
        usageName.stringValue = name
        roots = categories
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        let count = categories.reduce(0) { $0 + $1.children.reduce(0) { $0 + $1.children.count } }
        summaryLabel.stringValue = count == 0 ? L("No usages")
            : count == 1 ? L("1 usage") : L("%1$@ usages", String(count))
    }

    /// Shows a search's result: every group opened on its occurrences.
    func show(_ items: [GroupItem], truncated: Bool) {
        self.items = items
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        summaryLabel.stringValue = Self.summary(of: items, truncated: truncated)
    }

    static func summary(of items: [GroupItem], truncated: Bool) -> String {
        CodeSearchResult.summary(hits: items.reduce(0) { $0 + $1.children.count },
                                 functions: items.filter { $0.target != .description }.count,
                                 inDescription: items.contains { $0.target == .description },
                                 truncated: truncated)
    }

    /// Says what is happening instead of a result: reading, searching.
    func show(status: String) {
        summaryLabel.stringValue = status
    }

    /// Empties the list: the search it showed no longer stands.
    func clear() {
        items = []
        outline.reloadData()
        summaryLabel.stringValue = ""
    }

    // MARK: - The tree

    /// An occurrence's line shows no more than this many lines, the last
    /// cut short — as Xcode's does.
    static let hitLines = 3

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let row = CodePaneView.navigatorRowHeight
        guard let hit = item as? HitItem else { return row }
        // A long line wraps: the row is as tall as its lines, three at most.
        // The cell's width: the column's, which the inset list keeps clear
        // of the edges.
        let column = outlineView.numberOfColumns > 0 ? outlineView.rect(ofColumn: 0).width : outlineView.bounds.width
        let width = max(40, column - Self.hitInset - levelIndent - Self.hitTrailing - 4)
        let measured = Self.line(of: hit.hit)
            .boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let most = NSLayoutManager().defaultLineHeight(for: CodePaneView.navigatorBoldFont())
            * CGFloat(Self.hitLines)
        return max(row, ceil(min(measured, most)) + 2 * Self.hitPadding)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?,
                     item: Any) -> NSView? {
        if let category = item as? CategoryItem {
            let id = NSUserInterfaceItemIdentifier("category")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? CodeNavigatorCell
                ?? CodeNavigatorCell(identifier: id)
            cell.showsDisclosure(true)
            cell.showsCalls(expandable: true, expanded: outlineView.isItemExpanded(category))
            cell.onToggle = { [weak self] in self?.toggle(category) }
            cell.showsIcon(nil)
            cell.indent = 0
            // A heading as the navigator's kinds are: its words and count in
            // the headings' grey.
            let count = category.children.reduce(0) { $0 + $1.children.count }
            cell.line = NSAttributedString(
                string: category.title + " (\(count))",
                attributes: [.font: NSFont.systemFont(ofSize: CodePaneView.navigatorSize, weight: .semibold),
                             .foregroundColor: NSColor.secondaryLabelColor])
            return cell
        }
        if let group = item as? GroupItem {
            let id = NSUserInterfaceItemIdentifier("group")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? CodeNavigatorCell
                ?? CodeNavigatorCell(identifier: id)
            cell.showsDisclosure(true)
            // Under a usages heading a place is set in, as a node is under its kind.
            cell.indent = levelIndent
            cell.showsCalls(expandable: true, expanded: outlineView.isItemExpanded(group))
            cell.onToggle = { [weak self] in self?.toggle(group) }
            if group.target == .description {
                cell.showsSymbol("book")
            } else {
                cell.showsIcon(group.mark)
            }
            let line = NSMutableAttributedString()
            if let image = group.nameMark {
                let attachment = NSTextAttachment()
                attachment.image = image
                let font = CodePaneView.navigatorBoldFont()
                // Centred on the name's capitals, as the badge view stands
                // beside the heading.
                attachment.bounds = NSRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(),
                                           width: image.size.width, height: image.size.height)
                line.append(NSAttributedString(attachment: attachment))
                line.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
            if let name = group.group {
                line.append(NSAttributedString(string: name + CodePaneView.groupSeparator + " ", attributes: [
                    .font: CodePaneView.navigatorFont(), .foregroundColor: NSColor.secondaryLabelColor
                ]))
            }
            line.append(NSAttributedString(string: group.name, attributes: [
                .font: CodePaneView.navigatorBoldFont(), .foregroundColor: NSColor.labelColor
            ]))
            if !group.detail.isEmpty {
                line.append(NSAttributedString(string: " " + group.detail, attributes: [
                    .font: CodePaneView.navigatorFont(), .foregroundColor: NSColor.secondaryLabelColor
                ]))
            }
            cell.line = line
            return cell
        }
        guard let hit = item as? HitItem else { return nil }
        // The cell's glyph and insets are set as it is made, for one size: a
        // cell made at another zoom is not taken again.
        let id = NSUserInterfaceItemIdentifier("hit-\(CodePaneView.navigatorSize)-\(levelIndent)")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? CodeSearchHitCell ?? {
            let cell = CodeSearchHitCell()
            cell.identifier = id
            // The lines glyph Xcode puts before a found line, under the
            // group's mark.
            let glyph = NSImageView()
            glyph.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: CodePaneView.navigatorSize - 2, weight: .regular))
            glyph.contentTintColor = .tertiaryLabelColor
            glyph.setAccessibilityElement(false)
            glyph.translatesAutoresizingMaskIntoConstraints = false
            let text = NSTextField(wrappingLabelWithString: "")
            text.maximumNumberOfLines = Self.hitLines
            text.lineBreakMode = .byWordWrapping
            text.cell?.truncatesLastVisibleLine = true
            text.isSelectable = false
            text.translatesAutoresizingMaskIntoConstraints = false
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(glyph)
            cell.glyph = glyph
            cell.addSubview(text)
            cell.textField = text
            let firstLine = NSLayoutManager().defaultLineHeight(for: CodePaneView.navigatorFont())
            NSLayoutConstraint.activate([
                glyph.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.glyphInset + levelIndent),
                glyph.centerYAnchor.constraint(equalTo: cell.topAnchor,
                                               constant: Self.hitPadding + firstLine / 2),
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.hitInset + levelIndent),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Self.hitTrailing),
                text.topAnchor.constraint(equalTo: cell.topAnchor, constant: Self.hitPadding)
            ])
            return cell
        }()
        cell.line = Self.line(of: hit.hit)
        return cell
    }

    /// How far a place and its lines are set in: under a usages heading,
    /// as the navigator sets a node under its kind; nowhere in a search.
    var levelIndent: CGFloat { showsUsages ? CodePaneView.navigatorIndent : 0 }

    /// Where the lines glyph stands: under the group's mark.
    static var glyphInset: CGFloat { 4 + CodeNavigatorCell.disclosureRoom }
    /// Where an occurrence's line starts: under the group's name, past the
    /// chevron and the mark, as a group's functions stand under it.
    static var hitInset: CGFloat {
        glyphInset + CodeNavigatorIcon.side(forFontSize: CodePaneView.navigatorSize) + 5
    }
    static let hitTrailing: CGFloat = 4
    static let hitPadding: CGFloat = 3

    /// A result line's grey: darker than the secondary label's, which reads
    /// faint over a long list, and still apart from the bold match.
    static let hitText = NSColor(name: "CodeSearchHitText") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.72)
            : NSColor.black.withAlphaComponent(0.68)
    }

    /// The occurrence's line in the navigator's type, in `hitText`, the
    /// match in bold and the text's colour: the eye finds it in the line. A match
    /// far into a long line is brought forward, the start cut to "…".
    static func line(of hit: TextSearchHit) -> NSAttributedString {
        let shown = CodeSearchResult.shownLine(of: hit)
        let start = shown.match.lowerBound, end = shown.match.upperBound
        let text = NSMutableAttributedString(string: shown.text, attributes: [
            .font: CodePaneView.navigatorFont(), .foregroundColor: Self.hitText
        ])
        if end > start {
            text.addAttributes([.font: CodePaneView.navigatorBoldFont(),
                                .foregroundColor: NSColor.labelColor],
                               range: NSRange(location: start, length: end - start))
        }
        return text
    }

    /// A found line, a detail, wraps to the lines it needs.
    override var rowsWrap: Bool { true }

    /// A row chosen: a group opens its target, an occurrence its place.
    override func choose(_ item: AnyObject) {
        if let hit = item as? HitItem {
            onChoose?(hit.target, hit.hit)
        } else if let group = item as? GroupItem {
            onChoose?(group.target, nil)
        }
    }
}

/// A found line: on the selection's fill its grey and its match are drawn in
/// the selection's text colour, the match still in bold.
final class CodeSearchHitCell: NSTableCellView {
    /// The lines glyph before the line, in the selection's colour with it.
    weak var glyph: NSImageView?

    var line: NSAttributedString? {
        didSet { draw() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { draw() } }
    }

    private func draw() {
        let selected = backgroundStyle == .emphasized
        glyph?.contentTintColor = selected ? .alternateSelectedControlTextColor : .tertiaryLabelColor
        guard let line else { return }
        textField?.attributedStringValue = selected ? CodeNavigatorCell.onSelection(line) : line
    }
}
