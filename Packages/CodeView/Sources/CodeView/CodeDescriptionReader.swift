import AppKit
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

    /// Nothing read yet: the view stands empty until `show`.
    public func clear() { view.show(nil, loaded: false) }

    /// The words on screen, for a test.
    public var shownText: String { view.hasDescription ? view.shownText : view.placeholderText }
}
