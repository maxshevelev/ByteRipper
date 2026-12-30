import AppKit
import Localization
import MEATool

/// The dialog of Unlock FD: the question, or why nothing is changed. An
/// `NSAlert`, so it has the app's icon and the look of every other question
/// the app asks.
@MainActor final class MEACleaningAlert {
    private static let width: CGFloat = 320
    private static let markSize: CGFloat = 16

    let alert = NSAlert()

    init(asking lines: [MEACleaning.Line]) {
        alert.messageText = L("Unlock the flash descriptor?")
        alert.addButton(withTitle: L("Unlock FD"))
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        let body = NSStackView(views: lines.map { line in
            let mark = Self.symbol(line.isWarning ? "exclamationmark.triangle" : "info.circle",
                                   line.isWarning ? .systemOrange : .secondaryLabelColor)
            mark.widthAnchor.constraint(equalToConstant: Self.markSize).isActive = true
            mark.heightAnchor.constraint(equalToConstant: Self.markSize).isActive = true
            let label = NSTextField(wrappingLabelWithString: line.text.text(in: Localization.appLanguage))
            label.isSelectable = false
            label.preferredMaxLayoutWidth = Self.width - Self.markSize - 6
            label.widthAnchor.constraint(equalToConstant: Self.width - Self.markSize - 6).isActive = true
            let row = NSStackView(views: [mark, label])
            row.alignment = .top
            row.spacing = 6
            return row
        })
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        body.setFrameSize(body.fittingSize)
        alert.accessoryView = body
    }

    init(refusing reason: String) {
        alert.messageText = L("The flash descriptor was not changed")
        alert.informativeText = reason
        alert.addButton(withTitle: L("Close"))
        isRefusal = true
    }

    private var isRefusal = false

    /// `answer` is called once, when the dialog is closed: whether the user agreed.
    func present(on window: NSWindow, answer: @escaping (Bool) -> Void) {
        alert.beginSheetModal(for: window) { [isRefusal] response in
            answer(response == .alertFirstButtonReturn && !isRefusal)
        }
    }

    static func symbol(_ name: String, _ color: NSColor) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: name,
                              accessibilityDescription: name == "exclamationmark.triangle" ? L("Warning") : nil)
        image.contentTintColor = color
        return image
    }
}
