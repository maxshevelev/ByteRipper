import AppKit
import HelpUI
import ToolModuleKit
import UEFITool

// help: panel.uefi.ec-runtime-data
/// What a detail row's (i) opens: the row's name as the title and the words
/// the panel put behind it — for the EC run-time data, what the module's
/// review says of the value. The shape is the help popovers' own
/// (`HelpPopoverLayout`), as a setting's in the ME panel.
@MainActor final class UEFIFieldHelpPopover: HelpPopoverController {
    let help: FieldHelp
    /// The places it links to, under the words: a button each.
    let links: [UEFIDetailField.Link]
    private let onFollow: (UEFIDetailTable.Target) -> Void

    init(help: FieldHelp, links: [UEFIDetailField.Link], onFollow: @escaping (UEFIDetailTable.Target) -> Void) {
        self.help = help
        self.links = links
        self.onFollow = onFollow
        super.init()
    }

    @discardableResult
    static func show(_ help: FieldHelp, links: [UEFIDetailField.Link] = [], from anchor: NSView,
                     rect: NSRect? = nil, onFollow: @escaping (UEFIDetailTable.Target) -> Void = { _ in }) -> UEFIFieldHelpPopover {
        let controller = UEFIFieldHelpPopover(help: help, links: links, onFollow: onFollow)
        controller.present(from: anchor, rect: rect)
        return controller
    }

    override func makeContent() -> NSView {
        let body = HelpBodyView()
        body.show(HelpPopoverLayout.prose(help.text))
        return HelpPopoverLayout.build(title: HelpPopoverLayout.title(help.identifier), body: body,
                                       note: help.note.map(HelpPopoverLayout.note), footer: footer()).view
    }

    /// A link per place, in a wrapping row under the words.
    private func footer() -> NSView? {
        guard !links.isEmpty else { return nil }
        let buttons = links.enumerated().map { index, link -> NSButton in
            let button = NSButton(title: link.text, target: self, action: #selector(linkClicked(_:)))
            button.isBordered = false
            button.tag = index
            button.contentTintColor = .linkColor
            button.attributedTitle = NSAttributedString(string: link.text, attributes: [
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
        let target = links[sender.tag].target
        close()
        onFollow(target)
    }
}
