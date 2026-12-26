import Cocoa
import Localization
import HelpUI

/// How far a restore has got: the steps it goes through, how many of each are
/// done, and what it is working on now. What `RestoreProgressWindow` shows;
/// the restore reports here whether a window is up or not.
@MainActor final class RestoreProgress {
    enum Step: Int, CaseIterable {
        case files, changes, parts, windows

        var title: String {
            switch self {
            case .files: L("Opening the files")
            case .changes: L("Reading back the unsaved changes")
            case .parts: L("Opening the parts, the panels and the code")
            case .windows: L("Arranging the windows")
            }
        }
    }

    private(set) var step = Step.files
    /// How much of the step is done, 0 to 1.
    private(set) var fraction: Double = 0
    /// "3 of 7", for a step counted in things rather than in bytes.
    private(set) var count: String?
    /// The document being worked on.
    private(set) var item = ""
    private(set) var isFinished = false
    var onChange: (() -> Void)?

    private var done = 0
    private var total = 0

    /// The next step, of `total` things; 0 when it is measured by `fraction`.
    func begin(_ step: Step, total: Int = 0) {
        self.step = step
        self.total = total
        done = 0
        fraction = 0
        item = ""
        count = total > 1 ? L("%1$@ of %2$@", "0", "\(total)") : nil
        onChange?()
    }

    /// `name` is being worked on.
    func working(on name: String) {
        guard name != item else { return }
        item = name
        onChange?()
    }

    /// One more thing of the step is done.
    func advance() {
        guard done < total else { return }
        done += 1
        fraction = Double(done) / Double(total)
        if total > 1 { count = L("%1$@ of %2$@", "\(done)", "\(total)") }
        onChange?()
    }

    func report(_ fraction: Double) {
        self.fraction = min(max(fraction, 0), 1)
        onChange?()
    }

    func finish() {
        isFinished = true
        onChange?()
    }
}

/// The window over the app while a workspace or a project is put back
/// (`Design/WORKSPACE_PLAN.md`, "Restoring"): the app's icon, the steps, and
/// what is being opened. It is modal to the whole app, so nothing is edited in
/// a window whose content is still on its way, and it goes by itself.
@MainActor final class RestoreProgressWindow {
    private static let textWidth: CGFloat = 380
    private static let iconSize: CGFloat = 56
    private static let markSize: CGFloat = 16
    private static let margin: CGFloat = 20

    let panel: NSPanel
    private let progress: RestoreProgress
    private let steps = NSStackView()
    private let bar = NSProgressIndicator()
    private let itemLabel = NSTextField(labelWithString: "")
    private var shownStep: (step: RestoreProgress.Step, count: String?)?
    private var countLabel: NSTextField?
    private var isDone = false
    /// `close` waiting for the modal loop to be left.
    private var closed: CheckedContinuation<Void, Never>?
    private var isModal = false

    // help: workspace.restore-check
    init(title: String, progress: RestoreProgress) {
        self.progress = progress
        panel = NSPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.title = title
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .modalPanel
        // ⌘Q, a logout and a restart go on past it (`applicationShouldTerminate`).
        panel.preventsApplicationTerminationWhenModal = false
        panel.contentView = content(title: title)
        update()
        panel.setContentSize(panel.contentView?.fittingSize ?? .zero)
        progress.onChange = { [weak self] in self?.update() }
    }

    /// Puts the window up at once: the first files are opened before the run
    /// loop turns again.
    func show() {
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        draw()
    }

    /// Keeps the rest of the app out of reach until `close`. Started from the
    /// run loop itself: a modal loop inside a block of the main queue would
    /// hold back the very work it waits for. In the default mode only, so not
    /// inside an alert that such a block is showing.
    func holdTheApp() {
        RunLoop.main.perform(inModes: [.default]) { [self] in
            MainActor.assumeIsolated {
                guard !isDone else { return }
                isModal = true
                NSApp.runModal(for: panel)
                isModal = false
                closed?.resume()
                closed = nil
            }
        }
    }

    /// Takes the window down, and returns once the app is free again.
    func close() async {
        isDone = true
        progress.onChange = nil
        // Another modal window over this one — an alert the Finder's event
        // brought up — is answered first: stopping ends the innermost loop.
        while isModal, NSApp.modalWindow !== panel {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if isModal {
            await withCheckedContinuation { continuation in
                closed = continuation
                NSApp.stopModal()
                // The loop looks whether it was stopped after an event.
                if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: 0, context: nil,
                                                  subtype: 0, data1: 0, data2: 0) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        panel.orderOut(nil)
    }

    // MARK: - What it shows

    private func update() {
        if shownStep?.step != progress.step {
            fillSteps()
        } else if shownStep?.count != progress.count {
            countLabel?.stringValue = progress.count ?? ""
        }
        shownStep = (progress.step, progress.count)
        bar.doubleValue = progress.fraction
        // Never empty, so the window keeps its height.
        itemLabel.stringValue = progress.item.isEmpty ? " " : progress.item
        draw()
    }

    /// Drawn now: opening a file holds the main thread.
    private func draw() {
        guard panel.isVisible else { return }
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    private func fillSteps() {
        countLabel = nil
        steps.setViews(RestoreProgress.Step.allCases.map { step in
            let isCurrent = step == progress.step
            let mark: NSView
            if isCurrent {
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.startAnimation(nil)
                ControlHelp.describe(spinner, step.title)
                mark = spinner
            } else {
                let isDone = step.rawValue < progress.step.rawValue
                let image = NSImageView()
                image.image = NSImage(systemSymbolName: isDone ? "checkmark" : "circle.dotted",
                                      accessibilityDescription: nil)
                image.contentTintColor = isDone ? .secondaryLabelColor : .tertiaryLabelColor
                mark = image
            }
            let title = NSTextField(labelWithString: step.title)
            title.textColor = step.rawValue > progress.step.rawValue ? .tertiaryLabelColor : .labelColor
            title.lineBreakMode = .byTruncatingTail
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let count = NSTextField(labelWithString: isCurrent ? progress.count ?? "" : "")
            count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            count.textColor = .secondaryLabelColor
            if isCurrent { countLabel = count }
            let row = NSStackView(views: [mark, title, count])
            row.spacing = 6
            NSLayoutConstraint.activate([
                mark.widthAnchor.constraint(equalToConstant: Self.markSize),
                mark.heightAnchor.constraint(equalToConstant: Self.markSize),
                row.widthAnchor.constraint(equalToConstant: Self.textWidth),
            ])
            return row
        }, in: .leading)
    }

    private func content(title: String) -> NSView {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        titleLabel.lineBreakMode = .byTruncatingMiddle

        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 6

        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1

        itemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        itemLabel.textColor = .secondaryLabelColor
        itemLabel.lineBreakMode = .byTruncatingMiddle

        let text = NSStackView(views: [titleLabel, steps, bar, itemLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 8
        text.setCustomSpacing(12, after: titleLabel)
        text.setCustomSpacing(12, after: steps)

        let row = NSStackView(views: [icon, text])
        row.alignment = .top
        row.spacing = 16
        row.edgeInsets = NSEdgeInsets(top: Self.margin, left: Self.margin, bottom: Self.margin, right: Self.margin)
        row.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            // A row aligned at the top does not hold its bottom inset.
            text.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.margin),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            titleLabel.widthAnchor.constraint(equalToConstant: Self.textWidth),
            bar.widthAnchor.constraint(equalToConstant: Self.textWidth),
            itemLabel.widthAnchor.constraint(equalToConstant: Self.textWidth),
        ])
        return content
    }
}
