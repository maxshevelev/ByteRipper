import AppKit
import CodeAnalysis
import Localization

/// A module's card and its description as a PDF, to send to somebody: the
/// name, the card's fields, and the whole text of one revision in one language.
/// Set as on screen, always in the light colours and at a page's own size.
@MainActor
public enum ModuleDescriptionPDF {
    public struct Card {
        public let name: String
        public let fields: [(label: String, value: String)]
        /// What each page's foot says of the text's age: the revision.
        public let edition: String

        public init(name: String, fields: [(label: String, value: String)], edition: String) {
            self.name = name
            self.fields = fields
            self.edition = edition
        }
    }

    public struct Failure: Error {}

    static let size: CGFloat = 10.5
    private static let margin: CGFloat = 54

    /// Writes the PDF. Draws on the main actor: text tables are AppKit's.
    public static func write(_ card: Card, texts: DescriptionTexts, language: String, to url: URL) throws {
        let info = NSPrintInfo(dictionary: [:])
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        info.leftMargin = margin
        info.rightMargin = margin
        info.topMargin = margin
        info.bottomMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false

        let width = info.paperSize.width - 2 * margin
        let page = PageView(frame: NSRect(x: 0, y: 0, width: width, height: 100), textContainer: nil)
        page.foot = card.name + " · " + card.edition
        page.textStorage?.setAttributedString(document(card, texts: texts, language: language))
        if let layout = page.layoutManager, let container = page.textContainer { layout.ensureLayout(for: container) }
        page.sizeToFit()

        let operation = NSPrintOperation(view: page, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.jobTitle = card.name + " · " + card.edition
        guard operation.run(), FileManager.default.fileExists(atPath: url.path) else { throw Failure() }
    }

    /// The card, then the description.
    static func document(_ card: Card, texts: DescriptionTexts, language: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let title = NSMutableParagraphStyle()
        title.paragraphSpacing = size * 0.8
        out.append(NSAttributedString(string: card.name + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: size + 9, weight: .bold), .foregroundColor: NSColor.labelColor, .paragraphStyle: title]))
        let table = NSTextTable()
        table.numberOfColumns = 2
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.hidesEmptyCells = false
        for (row, field) in card.fields.enumerated() {
            for (column, words) in [field.label, field.value].enumerated() {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(size * 0.25, type: .absoluteValueType, for: .padding)
                cell.setContentWidth(column == 0 ? 18 : 82, type: .percentageValueType)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [cell]
                // A field's lines are one cell, a SHA-256 breaks anywhere.
                style.lineBreakMode = column == 0 ? .byWordWrapping : .byCharWrapping
                if words.contains(" ") { style.lineBreakMode = .byWordWrapping }
                out.append(NSAttributedString(string: words.replacingOccurrences(of: "\n", with: "\u{2028}") + "\n", attributes: [
                    // A digest fits its line.
                    .font: NSFont.systemFont(ofSize: words.count == 64 && !words.contains(" ") ? size - 1 : size), .paragraphStyle: style,
                    .foregroundColor: column == 0 ? NSColor.secondaryLabelColor : NSColor.labelColor]))
            }
        }
        // A line between the card and the text.
        let rule = NSTextBlock()
        rule.setWidth(0.5, type: .absoluteValueType, for: .border, edge: .minY)
        rule.setBorderColor(.separatorColor)
        rule.setValue(100, type: .percentageValueType, for: .width)
        let ruled = NSMutableParagraphStyle()
        ruled.textBlocks = [rule]
        let gap = NSMutableParagraphStyle()
        gap.maximumLineHeight = size * 0.5
        for style in [gap, ruled] {
            out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size * 0.5), .paragraphStyle: style]))
        }
        if texts.translations[language]?.isStale == true {
            let note = NSMutableParagraphStyle()
            note.paragraphSpacing = size * 0.8
            out.append(NSAttributedString(string: L("The English description is newer than this translation") + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: note]))
        }
        // The text's own title says the name again.
        let text = NSMutableAttributedString(attributedString: CodeDescriptionView(fixedSize: size).page(of: texts, in: language))
        let first = (text.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        if (text.string as NSString).substring(with: first).trimmingCharacters(in: .whitespacesAndNewlines) == card.name {
            text.deleteCharacters(in: first)
        }
        out.append(text)
        return out
    }

    /// The text as the printing draws it: light whatever the screen is, with
    /// the module, the revision and the page at the foot.
    private final class PageView: NSTextView {
        var foot = ""

        override init(frame: NSRect, textContainer: NSTextContainer?) {
            let storage = NSTextStorage(), layout = NSLayoutManager()
            let container = textContainer ?? NSTextContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            kept = storage
            super.init(frame: frame, textContainer: container)
            appearance = NSAppearance(named: .aqua)
            textContainerInset = .zero
            container.lineFragmentPadding = 0
            isVerticallyResizable = true
            isHorizontallyResizable = false
            maxSize = NSSize(width: frame.width, height: .greatestFiniteMagnitude)
            drawsBackground = false
            linkTextAttributes = [.foregroundColor: NSColor.linkColor]
        }

        /// A text view made by parts does not hold its storage.
        private let kept: NSTextStorage

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var pageHeader: NSAttributedString { NSAttributedString() }

        override var pageFooter: NSAttributedString {
            let operation = NSPrintOperation.current
            let pages = L("Page %1$@ of %2$@", operation?.currentPage ?? 1, operation?.pageRange.length ?? 1)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            return NSAttributedString(string: foot + " · " + pages, attributes: [
                .font: NSFont.systemFont(ofSize: 8), .foregroundColor: NSColor.darkGray, .paragraphStyle: style])
        }
    }
}
