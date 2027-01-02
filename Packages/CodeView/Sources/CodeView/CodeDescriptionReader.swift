import AppKit
import CodeAnalysis
import ToolModuleKit

/// A module's description, read where its code is not open: the code pane's
/// own description view, so the Markdown is set exactly as the Description
/// tab sets it. With no code beside it, a link into the code is plain text, and
/// there is no close button and no column of sections. It follows View ▸ Zoom
/// as the pane's does.
@MainActor
public final class CodeDescriptionReader: NSView {
    private let view = CodeDescriptionView()
    private var zoomWatch: NSObjectProtocol?

    override public init(frame: NSRect) {
        super.init(frame: frame)
        view.closeButton.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        zoomWatch = ToolPanelFont.observeZoom(whileShowing: self) { [weak self] in self?.view.redraw() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The description to show; nil says the module has none.
    public func show(_ markdown: String?) { view.show(markdown) }
    public func show(_ texts: DescriptionTexts) { view.show(texts) }
    /// The same description with other translations: what is on screen stays
    /// where its words do.
    public func refresh(_ texts: DescriptionTexts) { view.refresh(texts) }

    /// The choice of its language and the share button, for the owner's own
    /// title row: the description there has no title line to stand in.
    public func takeChrome() -> NSView { view.takeChrome() }

    /// The share button was pressed: the button, and the language on screen.
    public var onShare: ((NSButton, String) -> Void)? {
        get { view.onShare }
        set { view.onShare = newValue }
    }

    /// For a test.
    public var offersShare: Bool { view.offersShare }
    public func clickShare() { view.clickShare() }

    /// A choice of the language as a click makes it, for a test.
    public func chooseLanguage(_ title: String) { view.chooseLanguage(title) }

    /// Nothing read yet: the view stands empty until `show`.
    public func clear() { view.show(nil, loaded: false) }

    /// The words on screen, for a test.
    public var shownText: String { view.hasDescription ? view.shownText : view.placeholderText }
}
