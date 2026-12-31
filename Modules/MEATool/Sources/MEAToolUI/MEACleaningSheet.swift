import AppKit
import AppPalette
import HelpUI
import Localization
import LocalizedText
import MEATool

/// The sheet of Clear ME: draws what `MEACleaningWizard` says, in two columns,
/// with the app's icon beside the title as in the app's alerts. A window of its
/// own, since an alert has neither columns nor a way back.
@MainActor final class MEACleaningSheet: NSObject {
    private static let leftWidth: CGFloat = 370, rightWidth: CGFloat = 256
    private static let margin: CGFloat = 20, gutter: CGFloat = 16, markSize: CGFloat = 16
    private static let indent: CGFloat = 20
    private static var width: CGFloat { leftWidth + rightWidth + 2 * (margin + gutter) + 1 }
    /// What stays of the text on a screen too low even for a scrolled sheet.
    private static let leastHeight: CGFloat = 80

    private final class Flipped: NSView {
        override var isFlipped: Bool { true }
    }

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: true)
    private(set) var wizard: MEACleaningWizard
    /// Asks for a file; the answer comes back through `show(_:)`.
    var onChooseFile: () -> Void = {}
    /// Called once, when the sheet is closed: what to write, if anything.
    var onEnd: (MEACleaning.Plan?) -> Void = { _ in }

    /// The height the whole sheet may take: more than fits scrolls, so that the
    /// title and the buttons are always on the screen.
    private let room: CGFloat
    private let titleLabel = NSTextField(labelWithString: "")
    private let trailLabel = NSTextField(labelWithString: "")
    let scroll = NSScrollView()
    private let content = Flipped()
    private let header = NSStackView()
    private var bodyHeight: NSLayoutConstraint!
    private var page: MEACleaningWizard.Page?
    let cancel = NSButton(title: "", target: nil, action: nil)
    let back = NSButton(title: "", target: nil, action: nil)
    let action = NSButton(title: "", target: nil, action: nil)

    init(_ wizard: MEACleaningWizard, room: CGFloat) {
        self.wizard = wizard
        self.room = room
        super.init()
        window.isReleasedWhenClosed = false
        build()
        render()
    }

    /// The height a sheet over `window` may take: the screen's without the
    /// window's title bar and toolbar, as a sheet opens under them. A window
    /// that stands low is moved up (`bringOntoScreen`).
    static func room(over window: NSWindow) -> CGFloat {
        guard let screen = window.screen ?? NSScreen.main else { return .greatestFiniteMagnitude }
        let content = window.convertToScreen(window.contentLayoutRect)
        return screen.visibleFrame.height - (window.frame.maxY - content.maxY)
    }

    func present(on parent: NSWindow) {
        parent.beginSheet(window) { [self] response in
            onEnd(response == .OK ? wizard.plan : nil)
        }
    }

    func update(_ change: (inout MEACleaningWizard) -> Void) {
        change(&wizard)
        render()
    }

    // MARK: - Actions

    @objc private func cancelPressed() { window.sheetParent?.endSheet(window, returnCode: .cancel) }
    @objc private func backPressed() { update { $0.goBack() } }
    @objc private func filePressed() { onChooseFile() }
    @objc private func choicePressed(_ sender: NSButton) {
        guard let choice = MEACleaningWizard.Choice(rawValue: sender.identifier?.rawValue ?? "") else { return }
        update { $0.choose(choice) }
    }
    @objc private func actionPressed() {
        guard wizard.screen.isReady else { return }
        if wizard.isLast { window.sheetParent?.endSheet(window, returnCode: .OK) } else { update { $0.goOn() } }
    }

    // MARK: - The frame

    private func build() {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.setAccessibilityElement(false)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let titles = NSStackView(views: [titleLabel, trailLabel])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 4
        header.setViews([icon, titles], in: .leading)
        header.spacing = 12

        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        // Always drawn where there is more to read: an overlay scroller hides
        // that a warning is below.
        scroll.scrollerStyle = .legacy

        for (button, selector, key) in [(cancel, #selector(cancelPressed), "\u{1B}"),
                                        (back, #selector(backPressed), ""),
                                        (action, #selector(actionPressed), "\r")] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = selector
            button.keyEquivalent = key
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        }
        back.title = L("Back")
        let buttons = NSStackView()
        buttons.setViews([cancel], in: .leading)
        buttons.setViews([back, action], in: .trailing)
        buttons.spacing = 8

        let top = NSBox(), bottom = NSBox()
        top.boxType = .separator
        bottom.boxType = .separator
        let view = NSView()
        for part in [header, top, scroll, bottom, buttons] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        bodyHeight = scroll.heightAnchor.constraint(equalToConstant: 200)
        let inset = Self.margin
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: Self.width),
            icon.widthAnchor.constraint(equalToConstant: 44), icon.heightAnchor.constraint(equalToConstant: 44),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            header.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -inset),
            top.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor),
            bodyHeight,
            bottom.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            buttons.topAnchor.constraint(equalTo: bottom.bottomAnchor, constant: 11),
            buttons.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ] + [top, scroll, bottom].flatMap {
            [$0.leadingAnchor.constraint(equalTo: view.leadingAnchor),
             $0.trailingAnchor.constraint(equalTo: view.trailingAnchor)]
        })
        window.contentView = view
    }

    // MARK: - A page

    private func render() {
        let screen = wizard.screen
        titleLabel.stringValue = said(screen.title)
        window.title = titleLabel.stringValue
        trailLabel.isHidden = screen.trail.isEmpty
        trailLabel.attributedStringValue = trail(screen)
        cancel.title = screen.action == nil ? L("Close") : L("Cancel")
        back.isHidden = !screen.hasBack
        action.isHidden = screen.action == nil
        action.title = screen.action.map(said) ?? ""
        action.isEnabled = screen.isReady

        // The page is built anew: the keyboard stays where it was.
        let focus = (window.firstResponder as? NSView)?.identifier
        content.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 16
        if let intro = screen.intro {
            let label = text(said(intro), Self.width - 2 * Self.margin)
            y = place(label, x: Self.margin, y: y).maxY + 16
        }
        let left = column(screen.left, Self.leftWidth), right = column(screen.right, Self.rightWidth)
        let height = max(place(left, x: Self.margin, y: y).height,
                         place(right, x: Self.margin + Self.leftWidth + 2 * Self.gutter + 1, y: y).height)
        let line = NSBox(frame: NSRect(x: Self.margin + Self.leftWidth + Self.gutter, y: y, width: 1, height: height))
        line.boxType = .separator
        content.addSubview(line)
        fit(ceil(y + height + 16))
        if let focus, let view = descendant(of: content, focus) { window.makeFirstResponder(view) }
    }

    @discardableResult
    private func place(_ view: NSView, x: CGFloat, y: CGFloat) -> NSRect {
        content.addSubview(view)
        view.frame = NSRect(origin: NSPoint(x: x, y: y), size: view.fittingSize)
        return view.frame
    }

    private func fit(_ height: CGFloat) {
        content.setFrameSize(NSSize(width: Self.width, height: height))
        bodyHeight.constant = height
        guard let view = window.contentView else { return }
        let excess = window.frameRect(forContentRect: NSRect(origin: .zero, size: view.fittingSize)).height - room
        scroll.hasVerticalScroller = excess > 0
        scroll.verticalScrollElasticity = excess > 0 ? .automatic : .none
        if excess > 0 { bodyHeight.constant = max(Self.leastHeight, height - excess) }
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: view.fittingSize)).size
        // A sheet hangs from its window: it grows downwards.
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height),
                        display: true)
        // A choice on a page must not make it jump.
        if page != wizard.page { content.scroll(.zero) }
        page = wizard.page
        bringOntoScreen()
    }

    /// The system moves a window that stands low up for a sheet that opens, but
    /// not for one that grows. It puts the window back in either case when the
    /// sheet closes.
    private func bringOntoScreen() {
        guard let parent = window.sheetParent, let screen = parent.screen,
              !parent.styleMask.contains(.fullScreen) else { return }
        let below = screen.visibleFrame.minY - window.frame.minY
        guard below > 0 else { return }
        parent.setFrameOrigin(NSPoint(x: parent.frame.minX, y: parent.frame.minY + below))
    }

    private func trail(_ screen: MEACleaningWizard.Screen) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (index, step) in screen.trail.enumerated() {
            let isCurrent = index == screen.current
            out.append(NSAttributedString(
                string: said(step) + (index < screen.trail.count - 1 ? "   ›   " : ""),
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: isCurrent ? .semibold : .regular),
                             .foregroundColor: isCurrent ? NSColor.controlAccentColor : .tertiaryLabelColor]))
        }
        return out
    }

    // MARK: - Its parts

    private func said(_ text: LocalizedText) -> String { text.text(in: Localization.appLanguage) }

    private func column(_ blocks: [MEACleaningWizard.Block], _ width: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        for block in blocks {
            let view = self.view(block, width)
            // A heading that is not the first opens a group.
            if let last = stack.arrangedSubviews.last, isHeading(block) { stack.setCustomSpacing(14, after: last) }
            stack.addArrangedSubview(view)
        }
        return stack
    }

    private func isHeading(_ block: MEACleaningWizard.Block) -> Bool {
        switch block {
        case .heading, .title: return true
        default: return false
        }
    }

    private func view(_ block: MEACleaningWizard.Block, _ width: CGFloat) -> NSView {
        switch block {
        case .heading(let words):
            return text(said(words).localizedUppercase, width, .systemFont(ofSize: 11, weight: .semibold), .secondaryLabelColor)
        case .title(let words):
            return text(said(words), width, .systemFont(ofSize: 13, weight: .semibold))
        case .text(let words):
            return text(said(words), width)
        case .note(let words):
            return text(said(words), width, .systemFont(ofSize: 11), .secondaryLabelColor)
        case .file(let name):
            let label = text(name, width, .systemFont(ofSize: 13, weight: .medium))
            // A file's name need not have a place to break at.
            label.lineBreakMode = .byCharWrapping
            return label
        case .row(let mark, let words):
            return row(mark, said(words), width)
        case .setting(let name, let purpose):
            let nameWidth: CGFloat = 92
            return beside(text(name, nameWidth, .monospacedSystemFont(ofSize: 12, weight: .medium)),
                          text(said(purpose), width - nameWidth - 8, .systemFont(ofSize: 12), .secondaryLabelColor), 8)
        case .choice(let choice, let words, let isOn):
            let button = NSButton(radioButtonWithTitle: said(words), target: self, action: #selector(choicePressed))
            button.identifier = NSUserInterfaceItemIdentifier(choice.rawValue)
            button.state = isOn ? .on : .off
            return button
        case .fileButton(let words):
            let button = NSButton(title: said(words), target: self, action: #selector(filePressed))
            button.bezelStyle = .rounded
            button.identifier = NSUserInterfaceItemIdentifier("chooseFile")
            return button
        case .under(let blocks):
            let stack = column(blocks, width - Self.indent)
            stack.edgeInsets = NSEdgeInsets(top: 0, left: Self.indent, bottom: 0, right: 0)
            return stack
        }
    }

    private func row(_ mark: MEACleaningWizard.Mark, _ words: String, _ width: CGFloat) -> NSView {
        let sign: NSView
        switch mark {
        case .info: sign = MEACleaningAlert.symbol("info.circle", .secondaryLabelColor)
        case .warning: sign = MEACleaningAlert.symbol("exclamationmark.triangle", .systemOrange)
        case .done: sign = MEACleaningAlert.symbol("checkmark", .secondaryLabelColor)
        case .waiting: sign = MEACleaningAlert.symbol("circle.dotted", .tertiaryLabelColor)
        case .failed: sign = MEACleaningAlert.symbol("xmark", SemanticColors.bad)
        case .running:
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            ControlHelp.describe(spinner, words)
            sign = spinner
        }
        sign.widthAnchor.constraint(equalToConstant: Self.markSize).isActive = true
        sign.heightAnchor.constraint(equalToConstant: Self.markSize).isActive = true
        return beside(sign, text(words, width - Self.markSize - 6, nil,
                                 mark == .waiting ? .tertiaryLabelColor : .labelColor), 6)
    }

    private func beside(_ first: NSView, _ second: NSView, _ spacing: CGFloat) -> NSView {
        let stack = NSStackView(views: [first, second])
        stack.alignment = .top
        stack.spacing = spacing
        return stack
    }

    private func text(_ words: String, _ width: CGFloat, _ font: NSFont? = nil,
                      _ color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: words)
        label.font = font ?? .systemFont(ofSize: 13)
        label.textColor = color
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        return label
    }

    private func descendant(of view: NSView, _ identifier: NSUserInterfaceItemIdentifier) -> NSView? {
        for child in view.subviews {
            if child.identifier == identifier { return child }
            if let found = descendant(of: child, identifier) { return found }
        }
        return nil
    }
}
