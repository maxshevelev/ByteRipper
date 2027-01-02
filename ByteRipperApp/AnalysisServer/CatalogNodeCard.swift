import AppKit
import AppPalette
import CodeAnalysis
import CodeView
import HelpUI
import Localization
import ToolModuleKit

// help: window.analysis-server.card
/// The right side of the Analysis Server tab: what the node chosen in the
/// catalogue is. A board's models and firmware; a firmware's version, kind,
/// chip and how far its modules are reviewed; a module's readiness, where it
/// stands, its description, and the way to its code. With nothing chosen, a
/// line says what to do.
@MainActor
final class CatalogNodeCard: NSView {
    /// What the card shows, kept so a zoom step draws it again at the new
    /// size without reading anything.
    struct Content {
        /// The mark before the title, made again at each zoom's size.
        enum Mark {
            case look(CodeNavigatorLook.Mark)
            case readiness(ToolRowMarks.CodeReadiness)
        }

        var title: String
        var mark: Mark?
        var fields: [(label: String, value: String)]
        /// A sentence under the fields: what a node with no fields is.
        var sentence: String?
        /// A module's card: the button to its code, and its description.
        var isModule = false
    }

    /// The description's share button was pressed: the button, and the
    /// language on screen.
    var onShareDescription: ((NSButton, String) -> Void)? {
        get { descriptionReader.onShare }
        set { descriptionReader.onShare = newValue }
    }

    /// The button to the module's code was pressed.
    var onOpenCode: (() -> Void)?

    /// Whether the server gives out modules, so that their code opens from here.
    /// Where it does not, the card has no button and no word on it.
    var offersCode = true {
        didSet { if offersCode != oldValue { render() } }
    }

    private let hint = NSTextField(wrappingLabelWithString: "")
    private let titleIcon = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let fieldsHolder = NSStackView()
    private let sentence = NSTextField(wrappingLabelWithString: "")
    // help: window.analysis-server.card.open
    // The default button, as the module popover's: it wears the accent
    // colour, and Return in the tree opens the module chosen.
    private lazy var openButton = ToolPanelPopover.action(L("Open with Code"), target: self, action: #selector(openCode))
    private let codeNote = NSTextField(wrappingLabelWithString: "")
    /// The module's code is being loaded and its panel made: a bar beside the
    /// button, once that has taken a moment.
    private let openingBar = NSProgressIndicator()
    private var openingReveal: DispatchWorkItem?
    private(set) var isOpeningCode = false
    /// Whether the code can be opened from here (`setCode`).
    private var codeOpens = false
    /// How long a load goes on before the bar shows, as the code panel's.
    var openingShownAfter: TimeInterval = 0.3
    private let descriptionReader = CodeDescriptionReader()
    private let body = NSStackView()
    private var content: Content?
    private var zoomWatch: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        hint.alignment = .center
        hint.textColor = .tertiaryLabelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleIcon.imageScaling = .scaleNone
        titleIcon.setContentHuggingPriority(.required, for: .horizontal)
        let chrome = descriptionReader.takeChrome()
        chrome.setContentHuggingPriority(.required, for: .horizontal)
        titleField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [titleIcon, titleField])
        // At the card's right edge, as over a description in the code panel.
        header.addView(chrome, in: .trailing)
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        fieldsHolder.orientation = .vertical
        fieldsHolder.alignment = .leading
        sentence.textColor = .secondaryLabelColor
        openButton.isEnabled = false
        ControlHelp.describe(openButton, L("Opens the module's code, read from the analysis server"))
        codeNote.textColor = .secondaryLabelColor
        codeNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        openingBar.style = .bar
        openingBar.isIndeterminate = true
        openingBar.controlSize = .small
        openingBar.isHidden = true
        openingBar.widthAnchor.constraint(equalToConstant: 80).isActive = true
        ControlHelp.describe(openingBar, L("Loading the module's code"))
        let buttonRow = NSStackView(views: [openButton, openingBar, codeNote])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 10
        body.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 10, right: 16)
        for view in [header, fieldsHolder, sentence, buttonRow] { body.addArrangedSubview(view) }
        for view in [header, fieldsHolder, sentence, buttonRow] {
            view.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -32).isActive = true
        }
        body.setHuggingPriority(.required, for: .vertical)
        body.translatesAutoresizingMaskIntoConstraints = false
        descriptionReader.translatesAutoresizingMaskIntoConstraints = false
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        addSubview(descriptionReader)
        addSubview(hint)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: topAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            {
                // A board's card taller than the pane gives way here, not in
                // a conflict: the reader beneath it is hidden then.
                let top = descriptionReader.topAnchor.constraint(equalTo: body.bottomAnchor)
                top.priority = .defaultHigh
                return top
            }(),
            descriptionReader.topAnchor.constraint(greaterThanOrEqualTo: body.bottomAnchor),
            descriptionReader.leadingAnchor.constraint(equalTo: leadingAnchor),
            descriptionReader.trailingAnchor.constraint(equalTo: trailingAnchor),
            descriptionReader.bottomAnchor.constraint(equalTo: bottomAnchor),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)
        ])
        zoomWatch = ToolPanelFont.observeZoom(whileShowing: self) { [weak self] in self?.render() }
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The pane's ordinary background, as a document's: white in light mode.
    /// Within the card's bounds only: since macOS 14 a view does not clip to
    /// its bounds, and the rect to draw may reach over its neighbours — a
    /// fill of all of it covered the catalogue tree and the state line.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    // MARK: - What it shows

    /// Shows a node's card; nil shows the hint. A module's code state and
    /// description arrive later (`setCode`, `setDescription`).
    func show(_ content: Content?) {
        self.content = content
        // A module's own is the tab's to say: drawn again during a load, the
        // card keeps the bar it has.
        if content?.isModule != true { setOpeningCode(false) }
        codeOpens = false
        openButton.isEnabled = false
        codeNote.stringValue = ""
        descriptionReader.clear()
        render()
    }

    /// Adds or replaces a field once it has been read: where a module stands.
    func setField(_ label: String, to value: String) {
        guard var content else { return }
        if let index = content.fields.firstIndex(where: { $0.label == label }) {
            content.fields[index].value = value
        } else {
            content.fields.append((label, value))
        }
        self.content = content
        render()
    }

    /// Whether the module's code can be opened from here, and why not.
    func setCode(_ result: Result<Void, CatalogModuleOpening.Failure>) {
        switch result {
        case .success:
            codeOpens = true
            codeNote.stringValue = ""
        case .failure(let failure):
            codeOpens = false
            codeNote.stringValue = failure.message
        }
        openButton.isEnabled = codeOpens && !isOpeningCode
    }

    /// The code of the module on the card is being opened, or that is over.
    func setOpeningCode(_ opening: Bool) {
        guard opening != isOpeningCode else { return }
        isOpeningCode = opening
        openButton.isEnabled = codeOpens && !opening
        openingReveal?.cancel()
        openingReveal = nil
        guard opening else {
            openingBar.stopAnimation(nil)
            openingBar.isHidden = true
            return
        }
        guard openingShownAfter > 0 else {
            showOpeningBar()
            return
        }
        let reveal = DispatchWorkItem { [weak self] in self?.showOpeningBar() }
        openingReveal = reveal
        DispatchQueue.main.asyncAfter(deadline: .now() + openingShownAfter, execute: reveal)
    }

    private func showOpeningBar() {
        openingBar.isHidden = false
        openingBar.startAnimation(nil)
    }

    /// The module's description; an empty one says it has none.
    func setDescription(_ texts: DescriptionTexts) { descriptionReader.show(texts) }
    /// The same module's with other translations.
    func refreshDescription(_ texts: DescriptionTexts) { descriptionReader.refresh(texts) }
    /// The choice of its language as a click makes it, for a test.
    func chooseLanguage(_ title: String) { descriptionReader.chooseLanguage(title) }

    @objc private func openCode() { onOpenCode?() }

    // MARK: - Drawing

    private func render() {
        let font = ToolPanelFont.body()
        hint.font = font
        hint.stringValue = offersCode
            ? L("Choose a board, a firmware or a module to see what it is. Double-click a module to open its code.")
            : L("Choose a board, a firmware or a module to see what it is.")
        guard let content else {
            hint.isHidden = false
            body.isHidden = true
            descriptionReader.isHidden = true
            return
        }
        hint.isHidden = true
        body.isHidden = false
        titleField.font = .systemFont(ofSize: font.pointSize + 2, weight: .semibold)
        titleField.stringValue = content.title
        switch content.mark {
        case .look(let mark)?: titleIcon.image = CodeNavigatorLook.image(mark)
        case .readiness(let readiness)?:
            titleIcon.image = readiness.image(pointSize: font.pointSize + 2)
            titleIcon.contentTintColor = RowMarks.codeReviewed
        case nil: titleIcon.image = nil
        }
        titleIcon.isHidden = content.mark == nil
        for view in fieldsHolder.arrangedSubviews { view.removeFromSuperview() }
        if !content.fields.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            let list = ToolFieldList(fields: content.fields.map {
                ToolFieldList.Field(label: $0.label, value: NSAttributedString(string: $0.value, attributes: attributes))
            })
            fieldsHolder.addArrangedSubview(list)
            list.widthAnchor.constraint(equalTo: fieldsHolder.widthAnchor).isActive = true
        }
        sentence.font = font
        sentence.stringValue = content.sentence ?? ""
        sentence.isHidden = content.sentence == nil
        openButton.superview?.isHidden = !content.isModule || !offersCode
        codeNote.font = font
        descriptionReader.isHidden = !content.isModule
    }

    // MARK: - For a test

    var shownTitle: String { body.isHidden ? "" : titleField.stringValue }
    var shownFields: [(label: String, value: String)] { body.isHidden ? [] : content?.fields ?? [] }
    var shownSentence: String? { sentence.isHidden ? nil : sentence.stringValue }
    var shownHint: String? { hint.isHidden ? nil : hint.stringValue }
    var canOpenCode: Bool { !openButton.isHidden && openButton.superview?.isHidden == false && openButton.isEnabled }
    var showsOpenButton: Bool { !body.isHidden && openButton.superview?.isHidden == false }
    var showsOpeningBar: Bool { !openingBar.isHidden }
    var shownCodeNote: String { codeNote.stringValue }
    var shownDescription: String { descriptionReader.shownText }
    var offersShare: Bool { descriptionReader.offersShare }
    func clickShare() { descriptionReader.clickShare() }
}
