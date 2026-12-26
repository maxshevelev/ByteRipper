import AppKit
import HelpUI
import Localization
import MEATool

/// The one dialog of Clear ME: the steps while the changes are worked out, then
/// the question in the same place, or why the region is left as it is.
/// Nothing is written while it is up.
///
/// An `NSAlert`, so it has the app's icon and the look of every other question
/// the app asks. An alert's buttons cannot be added to once it is up: Clear ME
/// is there from the start and cannot be pressed until there is a question.
@MainActor final class MEACleaningAlert {
    private static let width: CGFloat = 320
    private static let markSize: CGFloat = 16

    let alert = NSAlert()
    private let steps: [MEACleaning.Step]
    private var isWorking = true
    private let agree: NSButton
    private let cancel: NSButton
    /// The accessory, one for the alert's whole life: an alert keeps an earlier
    /// one on screen under the new.
    private let box = NSView()
    private let body = NSStackView()

    init(steps: [MEACleaning.Step]) {
        self.steps = steps
        agree = alert.addButton(withTitle: L("Clear ME"))
        cancel = alert.addButton(withTitle: L("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        agree.isEnabled = false
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        body.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: box.topAnchor),
            body.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            body.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        alert.accessoryView = box
        showStep(steps.first)
    }

    /// `answer` is called once, when the dialog is closed: whether the user agreed.
    func present(on window: NSWindow, answer: @escaping (Bool) -> Void) {
        alert.beginSheetModal(for: window) { response in
            answer(response == .alertFirstButtonReturn)
        }
    }

    // MARK: - What it shows

    /// `step` is running: the ones before it are done.
    func showStep(_ step: MEACleaning.Step?) {
        guard isWorking, let step, let current = steps.firstIndex(of: step) else { return }
        let language = Localization.appLanguage
        fill(title: L("Working out the changes…"), rows: steps.enumerated().map { index, step in
            let title = step.title.text(in: language)
            let mark: NSView
            if index == current {
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.startAnimation(nil)
                ControlHelp.describe(spinner, title)
                mark = spinner
            } else {
                mark = Self.symbol(index < current ? "checkmark" : "circle.dotted",
                                   index < current ? .secondaryLabelColor : .tertiaryLabelColor)
            }
            return row(mark, title, index > current ? .tertiaryLabelColor : .labelColor)
        })
    }

    func ask(_ lines: [MEACleaning.Line]) {
        isWorking = false
        agree.isEnabled = true
        fill(title: L("Clear the ME region?"), rows: lines.map {
            row(Self.symbol($0.isWarning ? "exclamationmark.triangle" : "info.circle",
                            $0.isWarning ? .systemOrange : .secondaryLabelColor),
                $0.text.text(in: Localization.appLanguage), .labelColor)
        })
    }

    func refuse(_ reason: String) {
        isWorking = false
        agree.isHidden = true
        cancel.title = L("Close")
        fill(title: L("The ME region was not changed"), rows: [label(reason, .labelColor, width: Self.width)])
    }

    // MARK: - Its parts

    private func fill(title: String, rows: [NSView]) {
        alert.messageText = title
        rows.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        body.setViews(rows, in: .leading)
        // An alert places its accessory by its frame.
        box.setFrameSize(NSSize(width: Self.width, height: body.fittingSize.height))
        alert.layout()
    }

    private func row(_ mark: NSView, _ text: String, _ color: NSColor) -> NSView {
        mark.widthAnchor.constraint(equalToConstant: Self.markSize).isActive = true
        mark.heightAnchor.constraint(equalToConstant: Self.markSize).isActive = true
        let row = NSStackView(views: [mark, label(text, color, width: Self.width - Self.markSize - 6)])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 6
        return row
    }

    private func label(_ text: String, _ color: NSColor, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = color
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return label
    }

    private static func symbol(_ name: String, _ color: NSColor) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image.contentTintColor = color
        return image
    }
}
