import AppKit
import HelpUI

/// What a detail row's (i) opens: the row's name as the title and the words
/// the panel put behind it — for the EC run-time data, what the value or the
/// event means. The shape is the help popovers' own (`HelpPopoverLayout`), as
/// a setting's in the ME panel; every panel's (i) opens this one.
@MainActor public final class FieldHelpPopover: HelpPopoverController {
    public let help: FieldHelp
    /// The places it links to, under the words: a button each.
    public let links: [String]
    private let onLink: (Int) -> Void

    init(help: FieldHelp, links: [String], onLink: @escaping (Int) -> Void) {
        self.help = help
        self.links = links
        self.onLink = onLink
        super.init()
    }

    /// Shows `help` from `anchor`, with a button per link; a click on one
    /// closes the popover and follows it.
    @discardableResult
    public static func show<Target>(_ help: FieldHelp, links: [DetailTable<Target>.Link] = [], from anchor: NSView,
                                    rect: NSRect? = nil,
                                    onFollow: @escaping (Target) -> Void = { _ in }) -> FieldHelpPopover {
        let controller = FieldHelpPopover(help: help, links: links.map(\.text)) { index in
            onFollow(links[index].target)
        }
        controller.present(from: anchor, rect: rect)
        return controller
    }

    override public func makeContent() -> NSView {
        let body = HelpBodyView()
        body.show(HelpPopoverLayout.prose(help.text))
        return HelpPopoverLayout.build(title: HelpPopoverLayout.title(help.identifier), body: body,
                                       note: help.note.map(HelpPopoverLayout.note), footer: footer()).view
    }

    /// A link per place, in a wrapping row under the words.
    private func footer() -> NSView? {
        guard !links.isEmpty else { return nil }
        let buttons = links.enumerated().map { index, text -> NSButton in
            let button = NSButton(title: text, target: self, action: #selector(linkClicked(_:)))
            button.isBordered = false
            button.tag = index
            button.contentTintColor = .linkColor
            button.attributedTitle = NSAttributedString(string: text, attributes: [
                .foregroundColor: NSColor.linkColor, .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)])
            return button
        }
        let stack = NSStackView(views: buttons)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    @objc private func linkClicked(_ sender: NSButton) {
        guard links.indices.contains(sender.tag) else { return }
        close()
        onLink(sender.tag)
    }
}
