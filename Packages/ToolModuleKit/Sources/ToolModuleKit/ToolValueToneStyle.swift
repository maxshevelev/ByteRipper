import AppKit
import AppPalette
import Localization

/// How each tone is drawn: its colour, its font and the mark a passed check
/// carries.
public extension ToolValueTone {
    /// The colour the app draws it in.
    ///
    /// The tones are the app's meanings, so the colours are the app's palette
    /// (`SemanticColors`) rather than three shades mixed here: "Configured" in
    /// the ME panel and a granted permission in the UEFI one are the same green
    /// because they are the same statement.
    var color: NSColor {
        switch self {
        case .standard: return SemanticColors.plain
        case .good: return SemanticColors.good
        case .caution: return SemanticColors.caution
        case .bad: return SemanticColors.bad
        }
    }

    /// The font a value with this tone is drawn in: hex is monospaced so offsets
    /// and sizes line up down a list, everything else is the body font, bold
    /// when the value carries a status.
    func font(for value: String) -> NSFont {
        value.hasPrefix("0x")
            ? ToolPanelFont.monospacedDigits()
            : ToolPanelFont.body(weight: isStatus ? .bold : .regular)
    }

    /// The value as it is drawn: the text itself, and — ahead of it, for a tone
    /// that is a passed check — the tick that says so.
    ///
    /// In the attributed string rather than in a view beside the label, so the
    /// mark wraps and selects with what it marks: a value long enough to wrap
    /// carries its tick on the first line, and copying the row copies both.
    ///
    /// The tick and not a filled disc: at a label's size the disc's own tick is
    /// a few pixels across and the mark reads as a green dot on the row rather
    /// than as "this checks out".
    func attributedValue(_ value: String) -> NSAttributedString {
        let font = font(for: value)
        let result = NSMutableAttributedString()
        if self == .good, let tick = NSImage.tintedSymbol(
            "checkmark",
            configuration: .init(pointSize: font.pointSize, weight: .regular),
            color: color, accessibilityDescription: L("Done")) {
            let attachment = NSTextAttachment()
            attachment.image = tick
            // Sat on the text's baseline, not above it.
            attachment.bounds = NSRect(x: 0, y: font.descender, width: tick.size.width,
                                       height: tick.size.height)
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: " "))
        }
        result.append(NSAttributedString(string: value))
        result.addAttributes([.font: font, .foregroundColor: color],
                             range: NSRange(location: 0, length: result.length))
        return result
    }

    /// A verdict in this tone, and what it was read from in brackets after it
    /// in the ordinary drawing. One drawing for a
    /// verdict and its evidence wherever a panel shows one, so the ME
    /// Summary, a detail list and any later panel cannot come apart. An empty
    /// `evidence` is the verdict alone.
    func attributedValue(_ verdict: String, evidence: String) -> NSAttributedString {
        let drawn = NSMutableAttributedString(attributedString: attributedValue(verdict))
        if !evidence.isEmpty {
            drawn.append(ToolValueTone.standard.attributedValue(" (\(evidence))"))
        }
        return drawn
    }

    /// Draws `field` the way the app draws a labelled value — the font, the
    /// colour, and the mark a passed check carries. The one call every panel
    /// makes, so the same fact cannot read two ways in two of them.
    func draw(_ field: NSTextField, value: String) {
        // The field's own font and colour as well as the string's: a selectable
        // field hands its text to the field editor on a click, and the editor
        // takes the cell's font — the system default, a size smaller than the
        // panel's zoom — for whatever the attributes do not pin down.
        field.font = font(for: value)
        field.textColor = color
        field.attributedStringValue = attributedValue(value)
    }
}
