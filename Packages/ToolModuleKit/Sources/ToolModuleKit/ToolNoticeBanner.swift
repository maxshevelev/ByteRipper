import AppKit
import Localization

/// A warning above what it is about: a yellow plate, as macOS draws a notice,
/// with the warning sign and the words. Several warnings share one plate and
/// are listed in it. The code panel's New plate has the same
/// ground and edge (`Design/DESIGN_GUIDE.md` §6).
@MainActor public final class ToolNoticeBanner: NSView {
    /// A pale amber ground and a hairline of a deeper amber.
    public nonisolated static let ground = themed(light: 0xFFF8DE, dark: 0x3A331A)
    public nonisolated static let edge = themed(light: 0xE9D6A1, dark: 0x5E5226)
    public nonisolated static let cornerRadius: CGFloat = 7
    /// The room between the plate's edge and what is on it.
    private static let inset: CGFloat = 10

    public let notices: [String]

    public init(_ notices: [String]) {
        self.notices = notices
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        let font = ToolPanelFont.body()
        let sign = NSImageView()
        sign.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: L("Warning"))?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
        sign.contentTintColor = .systemOrange
        sign.translatesAutoresizingMaskIntoConstraints = false
        sign.setContentHuggingPriority(.required, for: .horizontal)
        sign.setContentCompressionResistancePriority(.required, for: .horizontal)
        let words = ToolWrappingLabel(string: "")
        words.attributedStringValue = Self.words(notices, font: font)
        addSubview(sign)
        addSubview(words)
        // The sign stands on the first line, however many there are.
        let line = NSLayoutManager().defaultLineHeight(for: font)
        NSLayoutConstraint.activate([
            sign.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            sign.centerYAnchor.constraint(equalTo: words.topAnchor, constant: line / 2),
            words.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 6),
            words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            words.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            words.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
        ])
    }

    /// One warning as it is, several as a list whose lines hang after the bullet.
    private static func words(_ notices: [String], font: NSFont) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        if notices.count > 1 {
            let indent = ceil(font.pointSize * 0.9)
            style.headIndent = indent
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            style.paragraphSpacing = 4
        }
        let text = notices.count > 1 ? notices.map { "•\t" + $0 }.joined(separator: "\n") : notices.first ?? ""
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override public var wantsUpdateLayer: Bool { true }

    override public func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Self.ground.cgColor
            layer?.borderColor = Self.edge.cgColor
        }
    }

    private nonisolated static func themed(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
    }
}
