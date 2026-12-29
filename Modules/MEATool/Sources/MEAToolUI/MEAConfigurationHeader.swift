import AppKit
import ToolModuleKit

/// The Configuration tab's column names: each with what the column holds under
/// it, and a hairline under them all. The names stand in the rows' own
/// component, so they are over the columns by construction, and no second set
/// of column arithmetic has to keep in step with the rows'.
@MainActor final class MEAConfigurationHeader: NSView {
    struct Column {
        let name: String
        let detail: String
    }

    /// Above the names of a floating header.
    static let floatingTop: CGFloat = 4

    /// Where the wheel goes: a header that floats is no part of the list under
    /// it. Nil in the list itself.
    weak var scrollTarget: NSScrollView?

    /// `inset` is kept on either side, over the header's own background, where
    /// it lies on the rows. Nil in the list itself.
    init(parameter: String, columns: [Column], nameWidth: CGFloat, inset: CGFloat? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let names = ToolFieldList(
            fields: [.init(label: "", value: Self.text(columns[0]),
                           second: columns.count > 1 ? Self.text(columns[1]) : nil)],
            nameWidth: nameWidth, offersSelection: false)
        let parameterName = NSTextField(labelWithString: parameter)
        parameterName.font = Self.detailFont
        parameterName.textColor = .secondaryLabelColor
        parameterName.translatesAutoresizingMaskIntoConstraints = false
        parameterName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        [names, parameterName, line].forEach(addSubview)

        let side = inset ?? 0
        // A closed panel is narrower than the two insets.
        let trailing = names.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side)
        trailing.priority = .required - 1
        NSLayoutConstraint.activate([
            names.topAnchor.constraint(equalTo: topAnchor, constant: inset == nil ? 0 : Self.floatingTop),
            names.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            trailing,
            parameterName.leadingAnchor.constraint(equalTo: names.leadingAnchor),
            // The name column: what was asked for, and never over half the row.
            parameterName.trailingAnchor.constraint(lessThanOrEqualTo: names.leadingAnchor, constant: nameWidth),
            parameterName.trailingAnchor.constraint(lessThanOrEqualTo: names.centerXAnchor),
            parameterName.bottomAnchor.constraint(equalTo: names.bottomAnchor),
            line.topAnchor.constraint(equalTo: names.bottomAnchor, constant: 4),
            line.leadingAnchor.constraint(equalTo: names.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: names.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isFloating = inset != nil
        // The same names a second time, for the eye only.
        if isFloating { setAccessibilityHidden(true) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var isFloating = false

    override func draw(_ dirtyRect: NSRect) {
        guard isFloating else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
    }

    /// Names for the columns, not a row: nothing in them is selected.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func scrollWheel(with event: NSEvent) {
        if let scrollTarget { scrollTarget.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    private static var detailFont: NSFont { .systemFont(ofSize: max(ToolPanelFont.size - 2, 9)) }

    private static func text(_ column: Column) -> NSAttributedString {
        let text = NSMutableAttributedString(string: column.name + "\n", attributes: [
            .font: ToolPanelFont.body(weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        text.append(NSAttributedString(string: column.detail, attributes: [
            .font: detailFont, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return text
    }
}
