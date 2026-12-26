import AppKit
import HelpUI
import Localization
import ToolModuleKit

/// The one sheet of Clear ME: the steps while the changes are worked out, then
/// the question in the same place, or why the region is left as it is.
/// Nothing is written while it is up.
@MainActor final class MEACleaningSheet: NSViewController {
    /// Called once, when the sheet is closed: whether the user agreed.
    var onAnswer: ((Bool) -> Void)?

    private static let width: CGFloat = 340
    private static let markSize: CGFloat = 16

    private let steps: [MEACleaning.Step]
    private var isWorking = true
    private let titleLabel = NSTextField(labelWithString: "")
    private let body = NSStackView()
    private let buttons = NSStackView()

    init(steps: [MEACleaning.Step]) {
        self.steps = steps
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [titleLabel, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: body)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = content
        showStep(steps.first)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        answer(false)
    }

    // MARK: - What it shows

    /// `step` is running: the ones before it are done.
    func showStep(_ step: MEACleaning.Step?) {
        guard isWorking, let step, let current = steps.firstIndex(of: step) else { return }
        fill(title: L("Working out the changes…"), rows: steps.enumerated().map { index, step in
            let mark: NSView
            if index == current {
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.startAnimation(nil)
                ControlHelp.describe(spinner, step.title)
                mark = spinner
            } else {
                mark = Self.symbol(index < current ? "checkmark" : "circle.dotted",
                                   index < current ? .secondaryLabelColor : .tertiaryLabelColor)
            }
            return row(mark, step.title, index > current ? .tertiaryLabelColor : .labelColor)
        }, buttons: [button(L("Cancel"), key: "\u{1b}", #selector(cancelPressed))])
    }

    func ask(_ lines: [MEACleaning.Line]) {
        isWorking = false
        fill(title: L("Clear the ME region?"), rows: lines.map {
            row(Self.symbol($0.isWarning ? "exclamationmark.triangle" : "info.circle",
                            $0.isWarning ? .systemOrange : .secondaryLabelColor), $0.text, .labelColor)
        }, buttons: [button(L("Cancel"), key: "\u{1b}", #selector(cancelPressed)),
                     button(L("Clear ME"), key: "\r", #selector(agreePressed))])
    }

    func refuse(_ reason: String) {
        isWorking = false
        fill(title: L("The ME region was not changed"),
             rows: [label(reason, .labelColor, width: Self.width)],
             buttons: [button(L("Close"), key: "\u{1b}", #selector(cancelPressed))])
    }

    // MARK: - Its parts

    private func fill(title: String, rows: [NSView], buttons shown: [NSButton]) {
        titleLabel.stringValue = title
        body.setViews(rows, in: .leading)
        buttons.setViews([NSView()] + shown, in: .leading)
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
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

    private func button(_ title: String, key: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.keyEquivalent = key
        return button
    }

    // MARK: - Its answer

    @objc private func cancelPressed() { close(agreed: false) }
    @objc private func agreePressed() { close(agreed: true) }

    private func close(agreed: Bool) {
        presentingViewController?.dismiss(self)
        answer(agreed)
    }

    private func answer(_ agreed: Bool) {
        let told = onAnswer
        onAnswer = nil
        told?(agreed)
    }
}
