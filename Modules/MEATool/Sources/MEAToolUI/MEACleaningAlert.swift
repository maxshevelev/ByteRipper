import AppKit
import HelpUI
import Localization
import MEATool

/// The dialog of Clear ME and of Unlock FD: the steps while the changes are
/// worked out, where there are any to show, then the question under them, or why
/// nothing is changed. The steps stay: they are often done before they can be
/// read. Nothing is written while it is up.
///
/// An `NSAlert`, so it has the app's icon and the look of every other question
/// the app asks. An alert's buttons cannot be added to once it is up: the action
/// is there from the start and cannot be pressed until there is a question.
@MainActor final class MEACleaningAlert {
    private static let width: CGFloat = 320
    private static let markSize: CGFloat = 16
    /// What stays of the text on a screen too low even for a scrolled dialog.
    private static let leastHeight: CGFloat = 80

    struct Words {
        let action: String
        let question: String
        let refusal: String

        static var clean: Words {
            Words(action: L("Clear ME"), question: L("Clear the ME region?"), refusal: L("The ME region was not changed"))
        }
        static var unlock: Words {
            Words(action: L("Unlock FD"), question: L("Unlock the flash descriptor?"),
                  refusal: L("The flash descriptor was not changed"))
        }
    }

    let alert = NSAlert()
    private let words: Words
    private let steps: [MEACleaning.Step]
    private var isWorking = true
    /// How many of the steps are done; the next one is running, or failed.
    private var stepsDone = 0
    private let agree: NSButton
    private let cancel: NSButton
    /// The accessory, one for the alert's whole life: an alert keeps an earlier
    /// one on screen under the new.
    private let box = NSScrollView()
    private let content = Content()
    private let body = NSStackView()
    /// The height the whole dialog may take.
    private let room: CGFloat

    private final class Content: NSView {
        override var isFlipped: Bool { true }
    }

    /// `room` is the height the dialog may take: more text than fits scrolls,
    /// so that the title and the buttons are always on the screen.
    init(_ words: Words, steps: [MEACleaning.Step] = [], room: CGFloat) {
        self.words = words
        self.room = room
        self.steps = steps
        agree = alert.addButton(withTitle: words.action)
        cancel = alert.addButton(withTitle: L("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        agree.isEnabled = false
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        box.documentView = content
        box.drawsBackground = false
        box.borderType = .noBorder
        // Always drawn where there is more to read: an overlay scroller hides
        // that a warning is below.
        box.scrollerStyle = .legacy
        box.autohidesScrollers = false
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: content.topAnchor),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            body.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        alert.accessoryView = box
        showStep(steps.first)
    }

    /// The height a dialog over `window` may take: the screen's without the
    /// window's title bar and toolbar, as a sheet opens under them. A window
    /// that stands low is moved up (`bringOntoScreen`).
    static func room(over window: NSWindow) -> CGFloat {
        guard let screen = window.screen ?? NSScreen.main else { return .greatestFiniteMagnitude }
        let content = window.convertToScreen(window.contentLayoutRect)
        return screen.visibleFrame.height - (window.frame.maxY - content.maxY)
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
        stepsDone = current
        fill(title: L("Working out the changes…"), rows: [])
    }

    func ask(_ lines: [MEACleaning.Line]) {
        isWorking = false
        stepsDone = steps.count
        agree.isEnabled = true
        fill(title: words.question, rows: lines.map {
            row(Self.symbol($0.isWarning ? "exclamationmark.triangle" : "info.circle",
                            $0.isWarning ? .systemOrange : .secondaryLabelColor),
                $0.text.text(in: Localization.appLanguage), .labelColor)
        })
    }

    func refuse(_ reason: String) {
        isWorking = false
        agree.isHidden = true
        cancel.title = L("Close")
        fill(title: words.refusal, rows: [label(reason, .labelColor, width: Self.width)])
    }

    // MARK: - Its parts

    /// The steps as they stand, and `rows` under them.
    private func fill(title: String, rows: [NSView]) {
        alert.messageText = title
        var views = stepRows()
        if let last = views.last, !rows.isEmpty {
            let line = NSBox()
            line.boxType = .separator
            line.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            views.append(line)
            body.setViews(views + rows, in: .leading)
            body.setCustomSpacing(10, after: last)
            body.setCustomSpacing(10, after: line)
        } else {
            body.setViews(views + rows, in: .leading)
        }
        let height = ceil(body.fittingSize.height)
        content.setFrameSize(NSSize(width: Self.width, height: height))
        place(height: height, scrolls: false)
        let excess = alert.window.frame.height - room
        if excess > 0 {
            place(height: max(Self.leastHeight, height - excess), scrolls: true)
        }
        content.scroll(.zero)
        bringOntoScreen()
    }

    /// The system moves a window that stands low up for a sheet that opens, but
    /// not for one that grows. It puts the window back in either case when the
    /// sheet closes.
    private func bringOntoScreen() {
        guard let window = alert.window.sheetParent, let screen = window.screen,
              !window.styleMask.contains(.fullScreen) else { return }
        let below = screen.visibleFrame.minY - alert.window.frame.minY
        guard below > 0 else { return }
        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY + below))
    }

    /// An alert places its accessory by its frame.
    private func place(height: CGFloat, scrolls: Bool) {
        box.hasVerticalScroller = scrolls
        box.verticalScrollElasticity = scrolls ? .automatic : .none
        let scroller = scrolls ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        box.setFrameSize(NSSize(width: Self.width + scroller, height: height))
        alert.layout()
    }

    private func stepRows() -> [NSView] {
        steps.enumerated().map { index, step in
            let title = step.title.text(in: Localization.appLanguage)
            guard index >= stepsDone else {
                return row(Self.symbol("checkmark", .secondaryLabelColor), title, .labelColor)
            }
            guard index == stepsDone else {
                return row(Self.symbol("circle.dotted", .tertiaryLabelColor), title, .tertiaryLabelColor)
            }
            guard isWorking else { return row(Self.symbol("xmark", .systemRed), title, .labelColor) }
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            ControlHelp.describe(spinner, title)
            return row(spinner, title, .labelColor)
        }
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

    static func symbol(_ name: String, _ color: NSColor) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: name,
                              accessibilityDescription: name == "exclamationmark.triangle" ? L("Warning") : nil)
        image.contentTintColor = color
        return image
    }
}
