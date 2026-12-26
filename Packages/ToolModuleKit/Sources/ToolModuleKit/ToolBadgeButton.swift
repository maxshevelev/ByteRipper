import AppKit

/// A panel-chrome button that is a word in a rounded frame, for what no symbol
/// says and the technician knows by name: the UEFI tree's `Lenovo DMI`,
/// `ASUS DMI` (`UEFITreeDisplay.dmiButtonTitle`), the ME Analyzer's `Clear ME`.
///
/// Drawn rather than built from a layer, so the frame and the word follow the
/// appearance: a layer's colour is a `CGColor` fixed when it was set.
public final class ToolBadgeButton: NSButton {
    private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    /// Room between the word and the frame, across.
    private static let inset: CGFloat = 5
    /// The frame's height, centred in the button's.
    private static let badgeHeight: CGFloat = 15
    /// The frame with a letter or two and the ellipsis: no narrower in a row.
    static let minimumWidth: CGFloat = 32

    public init(title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
    }

    public override var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    /// The frame and the word: fainter when the button cannot be pressed.
    private var ink: NSColor { isEnabled ? .secondaryLabelColor : .tertiaryLabelColor }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var attributedWord: NSAttributedString {
        // A word wider than the button is cut with an ellipsis.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: title, attributes: [
            .font: Self.font,
            .foregroundColor: ink,
            .paragraphStyle: paragraph,
        ])
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(attributedWord.size().width) + 2 * Self.inset, height: Self.badgeHeight)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let badge = NSRect(x: 0.5, y: ((bounds.height - Self.badgeHeight) / 2).rounded() + 0.5,
                           width: bounds.width - 1, height: Self.badgeHeight - 1)
        let path = NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4)
        if isHighlighted {
            NSColor.quaternaryLabelColor.setFill()
            path.fill()
        }
        ink.setStroke()
        path.lineWidth = 1
        path.stroke()
        // Centred on its capitals, not on its line: the line keeps room below
        // for descenders a word in capitals has none of, and centring that
        // lifts the word.
        let word = attributedWord
        let font = Self.font
        let baseline = isFlipped
            ? badge.midY + font.capHeight / 2
            : badge.midY - font.capHeight / 2
        let lineOrigin = isFlipped ? baseline - font.ascender : baseline + font.descender
        let size = word.size()
        let width = min(ceil(size.width), max(0, bounds.width - 2 * Self.inset))
        word.draw(in: NSRect(x: (bounds.width - width) / 2, y: lineOrigin,
                             width: width, height: ceil(size.height)))
    }
}
