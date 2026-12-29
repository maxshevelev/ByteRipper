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

    init(parameter: String, columns: [Column], nameWidth: CGFloat) {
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

        NSLayoutConstraint.activate([
            names.topAnchor.constraint(equalTo: topAnchor),
            names.leadingAnchor.constraint(equalTo: leadingAnchor),
            names.trailingAnchor.constraint(equalTo: trailingAnchor),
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Names for the columns, not a row: nothing in them is selected.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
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
