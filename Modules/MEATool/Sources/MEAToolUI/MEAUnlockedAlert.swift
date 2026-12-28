import AppKit
import DescriptorTables
import Localization
import MEATool
import MEFirmware
import ToolModuleCore
import ToolModuleKit
import UEFIImage

/// What Unlock FD has done: the change in the ME configuration, and the access
/// rights as the descriptor in the file now gives them.
@MainActor enum MEAUnlockedAlert {
    /// No row of these tables leads anywhere.
    private enum Nowhere: DetailTableTarget {
        case nowhere
        func followHint(in language: AppLanguage) -> String { "" }
    }

    /// `descriptor` is nil where the rights cannot be read back.
    static func make(_ outcome: DescriptorUnlocker.Outcome, descriptor: DescriptorInfo?) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L("Flash Descriptor Unlocked")
        // Return closes: a second press after the question's own must not leave
        // the panel.
        alert.addButton(withTitle: L("Show Descriptor")).keyEquivalent = ""
        alert.addButton(withTitle: L("Close")).keyEquivalent = "\r"

        let language = Localization.appLanguage
        let tables = descriptor.map { descriptor -> [DetailTable<Nowhere>] in
            [DescriptorAccessTables.masters(descriptor, in: language),
             DescriptorAccessTables.biosAccess(descriptor, in: language)].compactMap { $0 }
        } ?? []
        let grids = NSStackView(views: tables.map(block))
        grids.orientation = .horizontal
        grids.alignment = .top
        grids.spacing = 24
        let width = max(320, ceil(grids.fittingSize.width))

        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        body.translatesAutoresizingMaskIntoConstraints = false
        body.addArrangedSubview(DetailTableBlock.heading(title: L("ME configuration"), symbol: "gearshape").view)
        for line in MEADescriptorUnlock.changes(outcome) {
            let label = NSTextField(wrappingLabelWithString: line.text.text(in: language))
            label.font = ToolPanelFont.body()
            label.isSelectable = false
            let room = line.isWarning ? width - 22 : width
            label.preferredMaxLayoutWidth = room
            label.widthAnchor.constraint(lessThanOrEqualToConstant: room).isActive = true
            guard line.isWarning else {
                body.addArrangedSubview(label)
                continue
            }
            let row = NSStackView(views: [MEACleaningAlert.symbol("exclamationmark.triangle", .systemOrange), label])
            row.alignment = .firstBaseline
            row.spacing = 6
            body.addArrangedSubview(row)
        }
        if !tables.isEmpty, let last = body.arrangedSubviews.last {
            body.setCustomSpacing(16, after: last)
            body.addArrangedSubview(grids)
        }

        if let last = body.arrangedSubviews.last {
            body.setCustomSpacing(16, after: last)
        }
        // No key named: it differs between the systems the app runs on.
        let undo = NSTextField(labelWithString: L("The change can be undone."))
        undo.font = ToolPanelFont.body()
        undo.textColor = .secondaryLabelColor
        body.addArrangedSubview(undo)

        // An alert places its accessory by its frame.
        let box = NSView()
        box.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: box.topAnchor),
            body.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            body.widthAnchor.constraint(equalToConstant: width),
        ])
        box.setFrameSize(NSSize(width: width, height: ceil(body.fittingSize.height)))
        alert.accessoryView = box
        return alert
    }

    private static func block(_ table: DetailTable<Nowhere>) -> NSView {
        let block = NSStackView(views: [
            DetailTableBlock.heading(title: table.title, symbol: table.symbol).view,
            DetailTableView(table: table, onFollow: { _ in }),
        ])
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = DetailTableBlock.spacingUnderHeading
        return block
    }
}
