import AppKit
import HelpUI
import ToolModuleKit
import UEFITool

// help: panel.uefi.ec-runtime-data
/// What a detail table row's (i) opens: the row's name as the title and the
/// words the panel put behind it — for the EC run-time data, what the value
/// means in full. The shape is the help popovers' own (`HelpPopoverLayout`),
/// as a setting's in the ME panel.
@MainActor final class UEFIFieldHelpPopover: HelpPopoverController {
    let help: FieldHelp

    init(help: FieldHelp) {
        self.help = help
        super.init()
    }

    @discardableResult
    static func show(_ help: FieldHelp, from anchor: NSView, rect: NSRect? = nil) -> UEFIFieldHelpPopover {
        let controller = UEFIFieldHelpPopover(help: help)
        controller.present(from: anchor, rect: rect)
        return controller
    }

    override func makeContent() -> NSView {
        let body = HelpBodyView()
        body.show(HelpPopoverLayout.prose(help.text))
        return HelpPopoverLayout.build(title: HelpPopoverLayout.title(help.identifier), body: body,
                                       note: help.note.map(HelpPopoverLayout.note)).view
    }
}
