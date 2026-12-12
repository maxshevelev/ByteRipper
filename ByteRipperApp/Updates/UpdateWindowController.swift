import AppPalette
import Cocoa
import HelpUI
import Localization

/// The update dialog: what is new, and — when this copy can install it — the
/// download, its check and the relaunch, in one window with the app's icon.
///
/// It is an ordinary window, not a modal one: the download is async work on
/// the main actor, and a modal session (`runModal`) does not run it — the
/// bar stood at zero. The checker treats an open dialog as one on screen
/// (`UpdateWindowController.current`), so no second one is put over it.
@MainActor
final class UpdateWindowController: NSWindowController, NSWindowDelegate {
    private let release: Release
    private let running: AppVersion
    /// Why the app cannot install this release itself; `nil` when it can.
    private let obstacle: UpdateObstacle?
    private let installer: UpdateInstaller

    let titleLabel = NSTextField(labelWithString: "")
    let infoLabel = NSTextField(wrappingLabelWithString: "")
    /// Why the update cannot be installed here, or why it failed.
    let noteLabel = NSTextField(wrappingLabelWithString: "")
    let progressBar = NSProgressIndicator()
    let statusLabel = NSTextField(labelWithString: "")
    let primaryButton = NSButton(title: "", target: nil, action: nil)
    let secondaryButton = NSButton(title: "", target: nil, action: nil)
    let notesButton = NSButton(title: "", target: nil, action: nil)

    private var work: Task<Void, Never>?
    private let topRow = NSStackView()
    private let buttonRow = NSStackView()
    /// The new version is checked and waiting: the app quits once the
    /// dialog has closed.
    private var relaunchWhenClosed = false
    private static let textWidth: CGFloat = 340
    private static let margin: CGFloat = 20

    init(release: Release, running: AppVersion, obstacle: UpdateObstacle?,
         installer: UpdateInstaller = .shared) {
        self.release = release
        self.running = running
        self.obstacle = obstacle
        self.installer = installer
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
                            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        panel.title = L("Software Update")
        panel.isReleasedWhenClosed = false
        // Stays on screen while another app is in front: a download may be
        // running in it.
        panel.hidesOnDeactivate = false
        super.init(window: panel)
        panel.delegate = self
        build()
        showOffer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The dialog on screen, if one is; it keeps itself alive while open.
    private(set) static var current: UpdateWindowController?

    /// Shows the dialog in front of the app's windows.
    func present() {
        guard let window else { return }
        Self.current = self
        window.center()
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Layout

    private func build() {
        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 64),
                                     icon.heightAnchor.constraint(equalToConstant: 64)])

        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        for label in [infoLabel, noteLabel] {
            label.preferredMaxLayoutWidth = Self.textWidth
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        noteLabel.textColor = .secondaryLabelColor
        progressBar.style = .bar
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true
        statusLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor

        for button in [primaryButton, secondaryButton, notesButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        primaryButton.keyEquivalent = "\r"
        primaryButton.action = #selector(primaryChosen)
        secondaryButton.action = #selector(secondaryChosen)
        secondaryButton.keyEquivalent = "\u{1b}"
        notesButton.title = L("Release Notes")
        notesButton.action = #selector(openReleasePage)
        ControlHelp.describe(notesButton, L("Open the page of version %1$@ on GitHub", release.version.text))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = buttonRow
        buttons.setViews([notesButton, spacer, secondaryButton, primaryButton], in: .leading)
        buttons.orientation = .horizontal
        buttons.spacing = 12

        let text = NSStackView(views: [titleLabel, infoLabel, noteLabel, progressBar, statusLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 8
        text.setCustomSpacing(12, after: noteLabel)

        let top = topRow
        top.setViews([icon, text], in: .leading)
        top.orientation = .horizontal
        top.alignment = .top
        top.spacing = 16

        let root = NSStackView(views: [top, buttons])
        root.orientation = .vertical
        // Both rows take the width of the wider one: the text column is
        // fixed, but the buttons' titles are as long as the language makes
        // them, and the window grows to the row that needs it.
        root.alignment = .width
        root.spacing = 20
        root.edgeInsets = NSEdgeInsets(top: Self.margin, left: Self.margin, bottom: Self.margin, right: Self.margin)
        root.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window?.contentView = content
    }

    /// Sizes the window to what it shows: as wide as the wider row — the
    /// text column is fixed, the buttons are as long as the language makes
    /// them — and then as tall as that width needs.
    ///
    /// Measured, not left to the content view's `fittingSize`: that answered
    /// the text column's width and let a longer row of buttons run off the
    /// window's left edge.
    private func fit() {
        guard let window, let content = window.contentView else { return }
        let width = max(topRow.fittingSize.width, buttonRow.fittingSize.width) + 2 * Self.margin
        window.setContentSize(NSSize(width: width, height: max(content.frame.height, 1)))
        content.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: width, height: content.fittingSize.height))
    }

    // MARK: - States

    private enum Step { case offer, working, failed }
    private var step = Step.offer

    // help: app.update-offer
    private func showOffer() {
        step = .offer
        titleLabel.stringValue = L("ByteRipper %1$@ is available", release.version.text)
        var info = L("You have version %1$@.", running.text)
        if let summary = release.summary { info += "\n\n" + summary }
        infoLabel.stringValue = info
        noteLabel.stringValue = obstacle?.explanation ?? ""
        noteLabel.isHidden = obstacle == nil
        progressBar.isHidden = true
        statusLabel.isHidden = true
        if obstacle == nil {
            primaryButton.title = L("Install and Relaunch")
            ControlHelp.describe(primaryButton, L("Download version %1$@, check it, and start it in place of this one",
                                                  release.version.text))
            notesButton.isHidden = false
        } else {
            primaryButton.title = L("Open Release Page")
            ControlHelp.describe(primaryButton, L("Open the page of version %1$@ on GitHub, where the download is",
                                                  release.version.text))
            notesButton.isHidden = true
        }
        secondaryButton.title = L("Later")
        primaryButton.isHidden = false
        primaryButton.isEnabled = true
        fit()
    }

    /// Internal, not private: the layout test puts the dialog in each state.
    func show(_ phase: UpdateInstaller.Phase) {
        progressBar.isHidden = false
        statusLabel.isHidden = false
        switch phase {
        case .downloading(let received, let expected):
            if expected > 0 {
                progressBar.isIndeterminate = false
                progressBar.doubleValue = min(1, Double(received) / Double(expected))
                statusLabel.stringValue = L("Loading %1$@ of %2$@", Self.bytes(received), Self.bytes(expected))
            } else {
                progressBar.isIndeterminate = true
                progressBar.startAnimation(nil)
                statusLabel.stringValue = L("Loading %1$@", Self.bytes(received))
            }
        case .checking:
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            statusLabel.stringValue = L("Checking the signature…")
        }
        fit()
    }

    func showFailure(_ text: String) {
        step = .failed
        progressBar.stopAnimation(nil)
        progressBar.isHidden = true
        statusLabel.isHidden = true
        noteLabel.stringValue = text
        noteLabel.textColor = SemanticColors.bad
        noteLabel.isHidden = false
        primaryButton.title = L("Open Release Page")
        ControlHelp.describe(primaryButton, L("Open the page of version %1$@ on GitHub, where the download is",
                                              release.version.text))
        primaryButton.isHidden = false
        primaryButton.isEnabled = true
        notesButton.isHidden = true
        secondaryButton.title = L("Close")
        fit()
    }

    private static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        // "0 bytes", not "Zero KB": the amount is a number beside another.
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }

    // MARK: - Actions

    @objc private func primaryChosen() {
        switch step {
        case .offer where obstacle == nil:
            startInstalling()
        case .offer, .failed:
            openReleasePage()
            close()
        case .working:
            break
        }
    }

    @objc private func secondaryChosen() {
        work?.cancel()
        close()
    }

    @objc private func openReleasePage() {
        NSWorkspace.shared.open(release.page)
    }

    private func startInstalling() {
        step = .working
        noteLabel.isHidden = true
        primaryButton.isHidden = true
        notesButton.isHidden = true
        secondaryButton.title = L("Cancel")
        show(.downloading(received: 0, expected: release.download?.size ?? 0))
        fit()
        let release = release
        let running = running
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try await installer.prepare(release, running: running) { [weak self] phase in
                    self?.show(phase)
                }
                relaunchWhenClosed = true
                close()
            } catch is CancellationError {
                return
            } catch let failure as UpdateFailure {
                showFailure(failure.explanation)
            } catch {
                showFailure(UpdateFailure.downloadFailed.explanation)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        work?.cancel()
        if Self.current === self { Self.current = nil }
        // The quit starts once the window is gone, never from inside its
        // own close.
        if relaunchWhenClosed {
            let installer = installer
            DispatchQueue.main.async { installer.installAndRelaunch() }
        }
    }
}
