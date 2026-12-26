import AppKit

/// The buttons at the right end of a tool panel's top bar: badges with words
/// (`ToolBadgeButton`) and glyphs. As the bar narrows the badges shrink in
/// proportion, their words cut with an ellipsis; when even that is not enough,
/// buttons leave from the right end, and come back with the room.
///
/// A button is shown and hidden with `setShown`, never with its `isHidden`: the
/// row hides the ones that have no room itself.
public final class ToolButtonRow: NSView {
    private static let height: CGFloat = 18
    private static let glyphWidth: CGFloat = 18

    private let buttons: [NSButton]
    private let spacing: CGFloat
    private var unwanted: Set<ObjectIdentifier> = []

    /// `buttons` from left to right.
    public init(_ buttons: [NSButton], spacing: CGFloat) {
        self.buttons = buttons
        self.spacing = spacing
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        // As wide as its buttons and no wider, and narrower when the bar is.
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in buttons {
            // Placed by frame, in `layout`.
            button.translatesAutoresizingMaskIntoConstraints = true
            button.autoresizingMask = []
            addSubview(button)
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Whether the panel has a use for `button` now. Called after a change of a
    /// badge's title too: the row measures it again.
    public func setShown(_ button: NSButton, _ shown: Bool) {
        let wasShown = !unwanted.contains(ObjectIdentifier(button))
        if shown { unwanted.remove(ObjectIdentifier(button)) } else { unwanted.insert(ObjectIdentifier(button)) }
        if shown != wasShown { button.isHidden = !shown }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private var wanted: [NSButton] { buttons.filter { !unwanted.contains(ObjectIdentifier($0)) } }

    private static func item(_ button: NSButton) -> Item {
        guard button is ToolBadgeButton else { return Item(natural: glyphWidth, minimum: glyphWidth) }
        let width = button.intrinsicContentSize.width
        return Item(natural: width, minimum: min(width, ToolBadgeButton.minimumWidth))
    }

    public override var intrinsicContentSize: NSSize {
        let widths = wanted.map { Self.item($0).natural }
        return NSSize(width: widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)),
                      height: Self.height)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let shown = wanted
        let widths = Self.widths(of: shown.map(Self.item), spacing: spacing, in: bounds.width)
        // Against the trailing edge, whatever is left over.
        var x = bounds.width - widths.reduce(0, +) - spacing * CGFloat(max(0, widths.count - 1))
        for (index, button) in shown.enumerated() {
            let fits = index < widths.count
            if button.isHidden == fits { button.isHidden = !fits }
            guard fits else { continue }
            button.frame = NSRect(x: x, y: 0, width: widths[index], height: bounds.height)
            x += widths[index] + spacing
        }
    }

    // MARK: - The widths

    struct Item {
        var natural: CGFloat
        /// Equal to `natural` for a button that does not shrink.
        var minimum: CGFloat
    }

    /// The widths of the buttons that fit in `width`, from the left; the ones
    /// past the end of the answer have no room.
    static func widths(of items: [Item], spacing: CGFloat, in width: CGFloat) -> [CGFloat] {
        var items = items[...]
        func room() -> CGFloat { width - spacing * CGFloat(max(0, items.count - 1)) }
        // Half a point forgives a bar's fractional width.
        while !items.isEmpty, items.reduce(0, { $0 + $1.minimum }) > room() + 0.5 { items.removeLast() }

        // One factor for every button that shrinks; one it would take below its
        // minimum stays there, and the others share what is left.
        var fixed = Set(items.indices.filter { items[$0].minimum >= items[$0].natural })
        while true {
            let free = items.indices.filter { !fixed.contains($0) }
            let taken = fixed.reduce(0) { $0 + items[$1].minimum }
            let natural = free.reduce(0) { $0 + items[$1].natural }
            let factor = natural > 0 ? min(1, max(0, room() - taken) / natural) : 1
            let short = free.filter { items[$0].natural * factor < items[$0].minimum }
            guard short.isEmpty else { fixed.formUnion(short); continue }
            return items.indices.map { fixed.contains($0) ? items[$0].minimum : items[$0].natural * factor }
        }
    }
}
