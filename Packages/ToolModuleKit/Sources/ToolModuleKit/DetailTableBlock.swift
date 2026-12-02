import AppKit

/// A table as a detail list shows it under its rows: an icon and a heading,
/// then the table (`DetailTableView`) with the line that sums it up under it.
/// One shape for every panel that lists a table — the UEFI tree's detail and
/// the Code panel's Data tab.
@MainActor public enum DetailTableBlock {
    /// The heading: the table's icon and its title, side by side.
    public struct Heading {
        public let view: NSStackView
        public let icon: NSImageView
        public let title: NSTextField
    }

    public static func heading(title: String, symbol: String) -> Heading {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: ToolPanelFont.size, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        icon.isHidden = icon.image == nil
        icon.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: title)
        label.font = ToolPanelFont.body(weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false

        let view = NSStackView(views: [icon, label])
        view.orientation = .horizontal
        view.alignment = .firstBaseline
        view.spacing = 5
        view.translatesAutoresizingMaskIntoConstraints = false
        return Heading(view: view, icon: icon, title: label)
    }

    /// The table and, where it has one, the line that sums it up under it —
    /// one view, so a folding table shows and hides both together. The line
    /// wraps inside the list and is not selectable: it is a reading of the
    /// rows, not a value to copy. It is drawn in the ordinary colour
    /// (`DetailTable.note`): it says what the rows show, and neither a tone
    /// nor a quieter grey of its own.
    public static func body(_ grid: NSView, note: String?) -> NSView {
        guard let note, !note.isEmpty else { return grid }
        let label = ToolWrappingLabel(string: note)
        label.font = ToolPanelFont.body()
        label.textColor = .labelColor
        let body = NSStackView(views: [grid, label])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 4
        body.translatesAutoresizingMaskIntoConstraints = false
        // Against the body, not the list: the body is not in the list yet, and
        // a constraint across two hierarchies throws. The list that takes the
        // body keeps it inside its width, and so the line with it.
        label.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor).isActive = true
        return body
    }

    /// Space before a table and under its heading, in the list.
    public static let spacingAbove: CGFloat = 12
    public static let spacingUnderHeading: CGFloat = 8
}
