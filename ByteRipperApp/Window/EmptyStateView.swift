import AppPalette
import Cocoa
import HelpBook
import HelpUI
import Localization

/// Placeholder shown in empty mode (§3.1): a large system icon that opens the
/// file picker on click, a "Drop files here" headline, the up-to-two-files
/// hint, the app's own name and version, and drag-and-drop support (§4.3 empty
/// mode).
///
/// A newer release, when there is one, is announced under the version it is
/// newer than. The view is told about it rather than looking for it: asking
/// github.com is the app's business, not a view's (`GitHubReleases`).
// help: window.empty-state
final class EmptyStateView: NSView {
    /// Fired with the dropped file URLs; the view controller applies §4.3 rules.
    var onOpenFiles: (([URL]) -> Void)?

    /// Asks what letting the dragged pane go on an empty window would do; the
    /// controller answers, and the view accepts only when there is an answer.
    var paneDropOutcome: ((_ draggedPaneID: UUID, _ copying: Bool) -> PaneDrop.Outcome)?

    /// Fired with the path of a recent file the user clicked; the controller
    /// opens it the way File ▸ Open Recent does.
    var onOpenRecent: ((String) -> Void)?

    /// Fired when a dragged pane is let go on the empty window: it moves in, and
    /// the window stops being empty.
    var onPaneDropped: ((_ draggedPaneID: UUID, _ copying: Bool) -> Void)?

    /// Fired when Option goes down or up over this window, so the drop zones
    /// raised in the *other* windows can be re-captioned. Nothing here needs
    /// telling in return: an empty window has no caption to keep in step, only a
    /// cursor, and the cursor is the operation this view returns.
    /// See `PaneDropBandsView.onCopyModifierChanged`.
    var onCopyModifierChanged: ((Bool) -> Void)?

    /// Whether the pane drag in flight is asking to copy, as last read. Held so
    /// a change can be told from a repeat.
    private var draggedPaneIsCopying = false

    /// The muted grey shared by the icon and the headline — softer than the
    /// regular secondary text, so the landing screen reads as a hint, not a
    /// primary control. The palette's own colour for the landing screen, a
    /// family apart from a transient notice's: the empty window is waiting, not
    /// reporting, so it is the fainter of the two.
    private static let iconColor = EmptyStateColors.icon

    /// The icon is a third of the window's shorter side, capped so a huge
    /// window doesn't blow it up past this point.
    private static let maxIconSize: CGFloat = 400

    /// Fixed vertical distance (points) between the icon's visible bottom edge
    /// and the headline — constant no matter the icon size.
    private static let headlineGap: CGFloat = 48

    private let openButton = NSButton()

    /// The line announcing a newer release, under the version line. Hidden
    /// until there is a release to announce.
    private let releaseButton = LinkButton()

    /// Where that line goes when it is clicked, and what it says — held because
    /// the button's title is an attributed string and its page is not in it.
    private var releasePage: URL?
    private var releaseText = ""

    /// The release the landing screen tells about, under its own heading.
    /// Hidden while there is no release to tell about — the app is the one that
    /// knows whether there is (`ReleaseSource.releaseToAnnounce(comparedTo:)`).
    // help: window.empty-state.release-notes
    private let notesHeading = NSTextField(labelWithString: "")
    private let notesLabel = NSTextField(wrappingLabelWithString: "")
    private var notesSection: NSStackView?

    /// The row the bottom of the screen belongs to: the bookmarks on the left,
    /// the release notes on the right. Hidden while neither is on it.
    private var bottomRow: NSStackView?

    /// The state the bottom row was last sized for: its width and which
    /// sections are on it. A change to either is what a re-sizing is for —
    /// sizing it again on a layout pass where nothing changed would be a pass
    /// that asks for another pass.
    private var bottomRowState: (width: CGFloat, bookmarks: Bool, recents: Bool, notes: Bool)?

    /// The bookmark list shown under the hint, and the scroll view that bounds
    /// it. Hidden while the window has no marks.
    private let bookmarkGrid = NSGridView(views: [])
    private let bookmarkScroll = NSScrollView()
    /// The list's size, sized to its rows every time the list is rebuilt. Kept
    /// so the constants can be *updated*: activating a fresh pair on each
    /// rebuild left the old ones active too, and two different fixed heights on
    /// one scroll view is a constraint conflict on every layout pass after the
    /// second bookmark.
    private var bookmarkScrollHeight: NSLayoutConstraint?
    private var bookmarkScrollWidth: NSLayoutConstraint?
    private let bookmarkHeading = NSTextField(labelWithString: L("Bookmarks"))
    private var bookmarkSection: NSStackView?

    /// The recent files, under their own heading, on the bottom row's left. The
    /// bookmarks take that place when the window has any: they are this
    /// window's own, the recents are the app's. Hidden while there is nothing to
    /// show or the bookmarks have the place.
    // help: window.empty-state.recent-files
    private let recentHeading = NSTextField(labelWithString: L("Recent Files"))
    private let recentList = NSStackView()
    private var recentSection: NSStackView?
    /// The list's width, held for the same reason as `bookmarkScrollWidth`:
    /// updated, never stacked up.
    private var recentListWidth: NSLayoutConstraint?
    private var recentPaths: [String] = []
    private var hasBookmarks = false
    /// The width each left-hand list wants when it has the row to itself.
    private var bookmarkFittingWidth: CGFloat = 220
    private var recentFittingWidth: CGFloat = 220

    /// The tallest the list gets before it scrolls. A window kept open only for
    /// its marks should show them, not become a list with a landing screen
    /// stapled to the top of it.
    private static let maxBookmarkListHeight: CGFloat = 220

    /// The gap between the version line and the hint above it, tighter than the
    /// stack's own spacing: the version belongs to the hint, it is not another
    /// thing the landing screen is saying.
    private static let versionGap: CGFloat = 6

    /// The gap between the version and the newer-release line under it. Tighter
    /// than `versionGap` because these two are one subject — both are about
    /// which build this window is.
    private static let releaseGap: CGFloat = 4

    /// The gap between the hint and the bookmarks section, wider than the
    /// stack's own spacing.
    private static let bookmarkSectionGap: CGFloat = 30

    /// The gap between the two halves of the bottom row: the bookmarks and the
    /// release notes are different subjects, not two columns of one.
    private static let bottomRowGap: CGFloat = 36

    /// The air around the bottom row, on both sides together: the row never
    /// touches the window's edges, whatever it is split into.
    private static let bottomRowInset: CGFloat = 96

    /// The widest a half of the bottom row gets. Past it, a wider window gives
    /// the screen air, not text.
    private static let maxBottomRowHalf: CGFloat = 400

    /// The narrowest a half of the bottom row gets: the bookmarks keep their
    /// own minimum, and a half that could not show them is no half at all.
    private static let minBottomRowHalf: CGFloat = 200

    /// The widest the notes wrap to when they take the bottom row alone — a
    /// paragraph's measure, not the window's width.
    private static let maxNotesWidth: CGFloat = 520

    /// The app's name and version, as the landing screen signs off with them:
    /// "ByteRipper 0.8.2". Read from the bundle rather than written here, so the
    /// number has one home — `MARKETING_VERSION` in `project.yml`.
    static var appNameAndVersion: String {
        let info = Bundle.main.infoDictionary
        let name = info?["CFBundleDisplayName"] as? String
            ?? info?["CFBundleName"] as? String
            ?? "ByteRipper"
        guard let version = info?["CFBundleShortVersionString"] as? String,
              !version.isEmpty else { return name }
        return "\(name) \(version)"
    }

    /// The air a launch window leaves above the icon's visible top edge and
    /// below the last line of the screen — the same both ways, and wider than
    /// any gap inside the screen, so the content reads as one block with the
    /// window around it.
    static let launchMargin: CGFloat = 64

    /// The vertical stack holding the icon, headline and hint — kept so
    /// `updateIconSize()` can adjust the icon–headline gap per size.
    private var contentStack: NSStackView?

    /// The stack's vertical centring, shifted down by half the icon's
    /// overhang: centred by its frame, the stack left less air above the
    /// visible icon than below the last line.
    private var contentCentre: NSLayoutConstraint?

    /// How far the visible icon reaches above the stack's top edge, at the
    /// current size (`setIconSize`).
    private var iconTopOverhang: CGFloat = 0

    /// Fired when what the screen shows changes its height — the release
    /// notes arriving after the window is up — so the window can fit it again.
    var onContentHeightChange: (() -> Void)?

    init() {
        super.init(frame: .zero)
        setUp()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUp() {
        wantsLayer = true
        layer?.cornerRadius = 4

        // The icon doubles as the Open File button — clicking it opens the
        // picker through the same responder-chain action the old button used.
        openButton.target = nil
        openButton.action = #selector(MainViewController.presentOpenPanel)
        openButton.isBordered = false
        openButton.imagePosition = .imageOnly
        // No `setButtonType`: the default momentary push-in dims the icon while
        // it is held. `.momentaryChange` would swap in `alternateImage`, which
        // this button does not have, so a press showed nothing.
        openButton.contentTintColor = Self.iconColor
        openButton.setAccessibilityLabel(L("Open File"))  // §15

        let titleLabel = NSTextField(labelWithString: L("Drop files here"))
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.textColor = Self.iconColor

        let hintLabel = NSTextField(labelWithString:
            L("Up to two files can be compared side by side.")
        )
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .center
        hintLabel.font = .systemFont(ofSize: 13)

        // The one screen where a `?` is worth more than anywhere else: a window
        // with nothing open is where a new user arrives, and "what is this for"
        // is the question they have. It opens the page that answers exactly
        // that, and the `?` sits beside the hint rather than in the stack's own
        // column so the landing screen keeps its shape.
        let help = HelpButton.standard(for: .topic(.overview),
                                       tooltip: L("What ByteRipper is for"))
        let hintRow = NSStackView(views: [hintLabel, help])
        hintRow.orientation = .horizontal
        hintRow.alignment = .centerY
        hintRow.spacing = 6

        // Which app this is and which build of it, under the hint: the one line
        // that answers "what am I looking at" on a window with no file open, and
        // what a bug report gets quoted from.
        let versionLabel = NSTextField(labelWithString: Self.appNameAndVersion)
        versionLabel.textColor = .tertiaryLabelColor
        versionLabel.alignment = .center
        versionLabel.font = .systemFont(ofSize: 14, weight: .semibold)

        // The newer-release line is a button rather than a link inside a text
        // field: a label's link is all but invisible — it is found by hovering,
        // and only after the pointer is already where the link was — while this
        // line exists to be noticed and clicked. What it opens is set by
        // `showAvailableRelease`, which no caller has called yet.
        releaseButton.bezelStyle = .inline
        releaseButton.isBordered = false
        releaseButton.target = self
        releaseButton.action = #selector(openReleasePage)
        releaseButton.isHidden = true

        // The version and the line under it, held together as one subject: the
        // gap between them is not the stack's, and the bookmark section's gap
        // below them must not move when one of the two is hidden.
        let versionBlock = NSStackView(views: [versionLabel, releaseButton])
        versionBlock.orientation = .vertical
        versionBlock.alignment = .centerX
        versionBlock.spacing = Self.releaseGap

        let stackView = NSStackView()
        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = 14
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(openButton)
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(hintRow)
        stackView.addArrangedSubview(versionBlock)
        stackView.addArrangedSubview(makeBottomRow())
        stackView.setCustomSpacing(Self.versionGap, after: hintRow)
        // More air than the stack's usual rhythm: the bottom row is a different
        // subject from the landing screen above it, not the next line of it.
        stackView.setCustomSpacing(Self.bookmarkSectionGap, after: versionBlock)
        addSubview(stackView)
        contentStack = stackView

        let centre = stackView.centerYAnchor.constraint(equalTo: centerYAnchor)
        contentCentre = centre
        NSLayoutConstraint.activate([
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            centre,
        ])

        // Sets the icon image and the icon–headline gap (which depends on the
        // symbol's built-in padding).
        updateIconSize()

        // A pane can be dropped here too: an empty window is the most obvious
        // place to put one (`Design/PANE_DRAG_PLAN.md`).
        registerForDraggedTypes([.fileURL, .fileNames, .pane])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The window size is only known once the view is in a window; rescale
        // the icon for the real window the view lands in.
        updateIconSize()
        // …and size the bottom row to the window it lands in.
        updateBottomRow()
    }

    override func layout() {
        super.layout()
        // Resizing the window changes its shorter side, so the icon must scale
        // along with it.
        updateIconSize()
        // …and the bottom row's halves change with its width.
        updateBottomRow()
    }

    private var currentIconSize: CGFloat = 0

    /// Sizes the icon to a third of the window's shorter side, capped at
    /// `maxIconSize`. Falls back to a fixed 96pt when there's no window yet
    /// (e.g. in headless tests).
    /// The bottom of the screen: the bookmarks on the left, the release notes
    /// on the right, each in its own section and the row hidden while neither
    /// is on it. One section shown, it keeps the size it wants and the row
    /// follows; both shown, the row splits into two equal halves.
    private func makeBottomRow() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        // The sections' headings, not their content, line up.
        row.alignment = .top
        row.spacing = Self.bottomRowGap
        row.addArrangedSubview(makeBookmarkSection())
        row.addArrangedSubview(makeRecentSection())
        row.addArrangedSubview(makeNotesSection())
        row.isHidden = true
        bottomRow = row
        return row
    }

    /// The release notes section: a heading and the summary under it.
    private func makeNotesSection() -> NSView {
        // In the landing screen's own muted grey: the headline above is it,
        // and what the section is about is which build this window is — the
        // same subject as the version line, not a new subject of its own.
        notesHeading.font = .systemFont(ofSize: 13, weight: .semibold)
        notesHeading.textColor = Self.iconColor
        notesHeading.alignment = .left

        notesLabel.font = .systemFont(ofSize: 13)
        notesLabel.textColor = .secondaryLabelColor
        notesLabel.lineBreakMode = .byWordWrapping
        notesLabel.maximumNumberOfLines = 0

        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        section.addArrangedSubview(notesHeading)
        section.addArrangedSubview(notesLabel)
        section.isHidden = true
        notesSection = section
        return section
    }

    /// Sizes the bottom row to what is on it.
    ///
    /// One section, it takes the size it wants and the row follows — the
    /// bookmarks keep their own width, the notes wrap at a paragraph's
    /// measure. Both, the row splits into two equal halves, each no wider than
    /// the room the window leaves and no narrower than the bookmarks' own
    /// minimum: a half that could not show the list is no half at all.
    private func updateBottomRow() {
        let width = bounds.width
        let showingBookmarks = !(bookmarkSection?.isHidden ?? true)
        let showingRecents = !(recentSection?.isHidden ?? true)
        let showingNotes = !(notesSection?.isHidden ?? true)
        let showingLeft = showingBookmarks || showingRecents
        bottomRow?.isHidden = !showingLeft && !showingNotes
        guard width != bottomRowState?.width
            || showingBookmarks != bottomRowState?.bookmarks
            || showingRecents != bottomRowState?.recents
            || showingNotes != bottomRowState?.notes
        else { return }
        bottomRowState = (width, showingBookmarks, showingRecents, showingNotes)

        guard showingLeft && showingNotes else {
            // Alone, each section keeps the size it wants.
            bookmarkScrollWidth?.constant = bookmarkFittingWidth
            recentListWidth?.constant = recentFittingWidth
            if showingNotes {
                notesLabel.preferredMaxLayoutWidth =
                    max(240, min(Self.maxNotesWidth, width - Self.bottomRowInset))
            }
            return
        }
        let room = width - Self.bottomRowInset - Self.bottomRowGap
        let half = max(Self.minBottomRowHalf,
                       min(Self.maxBottomRowHalf, room / 2))
        // The list keeps its one width constraint; in the split its constant
        // is its half rather than its fitting width, and the notes wrap at
        // the same width, which is what makes the two halves equal.
        if showingBookmarks { bookmarkScrollWidth?.constant = half }
        if showingRecents { recentListWidth?.constant = half }
        notesLabel.preferredMaxLayoutWidth = half
    }

    /// The recent files section: a heading and one clickable row per file.
    ///
    /// The same list as File ▸ Open Recent, put where a window with nothing in
    /// it is looking: the usual next step is to open what was open yesterday.
    private func makeRecentSection() -> NSView {
        recentHeading.font = .systemFont(ofSize: 13, weight: .semibold)
        recentHeading.textColor = Self.iconColor
        recentHeading.alignment = .left

        recentList.orientation = .vertical
        recentList.alignment = .leading
        recentList.spacing = 4
        recentList.translatesAutoresizingMaskIntoConstraints = false
        let width = recentList.widthAnchor.constraint(equalToConstant: recentFittingWidth)
        width.isActive = true
        recentListWidth = width

        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        section.addArrangedSubview(recentHeading)
        section.addArrangedSubview(recentList)
        section.isHidden = true
        recentSection = section
        return section
    }

    /// Shows the recent files, or hides the section when there are none — or
    /// when the window has bookmarks, which take the place.
    ///
    /// Paths, not URLs: that is what `RecentFilesStore` keeps, and what the
    /// controller opens them from. Files that are gone are the caller's to
    /// leave out — a row that cannot be opened is a ghost.
    func setRecentFiles(_ paths: [String]) {
        recentPaths = paths
        while let row = recentList.arrangedSubviews.first {
            recentList.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        var widest: CGFloat = 0
        for path in paths {
            let row = LinkButton()
            row.isBordered = false
            row.bezelStyle = .inline
            row.alignment = .left
            row.target = self
            row.action = #selector(openRecentRow(_:))
            row.identifier = NSUserInterfaceItemIdentifier(path)
            row.cell?.lineBreakMode = .byTruncatingMiddle
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let title = Self.recentRowTitle(path)
            row.attributedTitle = title
            ControlHelp.describe(row, L("Open “%1$@”", (path as NSString).lastPathComponent))
            row.toolTip = path
            recentList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentList.widthAnchor).isActive = true
            widest = max(widest, title.size().width)
        }
        recentFittingWidth = min(Self.maxBottomRowHalf, max(220, ceil(widest) + 8))
        refreshLeftSections()
    }

    /// A row's text: the file's name, then the folder it is in, fainter.
    private static func recentRowTitle(_ path: String) -> NSAttributedString {
        let name = (path as NSString).lastPathComponent
        let folder = ((path as NSString).deletingLastPathComponent as NSString)
            .abbreviatingWithTildeInPath
        let title = NSMutableAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor,
        ])
        title.append(NSAttributedString(string: "  \(folder)", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]))
        return title
    }

    @objc private func openRecentRow(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        onOpenRecent?(path)
    }

    /// Which of the two left-hand sections the row shows: the bookmarks when
    /// there are any, the recent files otherwise.
    private func refreshLeftSections() {
        bookmarkSection?.isHidden = !hasBookmarks
        recentSection?.isHidden = hasBookmarks || recentPaths.isEmpty
        updateBottomRow()
    }

    /// The bookmarks section: a heading and a read-only list.
    ///
    /// It is the answer to what an empty window is *for*. The marks belong to
    /// the window rather than to a file (§20), so closing the last dump leaves a
    /// window that still holds them — and until now said nothing about it, which
    /// made it look like a window with no reason to exist.
    private func makeBookmarkSection() -> NSView {
        // In the bookmark colour, and big enough to be a heading rather than a
        // caption: it names what the list is, and the purple ties it to the
        // addresses under it and to the marks those addresses point at (§20.4).
        bookmarkHeading.font = .systemFont(ofSize: 13, weight: .semibold)
        bookmarkHeading.textColor = HexTheme.bookmarkColor
        bookmarkHeading.alignment = .left

        bookmarkGrid.rowSpacing = 4
        bookmarkGrid.columnSpacing = 10
        bookmarkGrid.translatesAutoresizingMaskIntoConstraints = false

        bookmarkScroll.translatesAutoresizingMaskIntoConstraints = false
        bookmarkScroll.hasVerticalScroller = true
        bookmarkScroll.drawsBackground = false
        bookmarkScroll.borderType = .noBorder
        bookmarkScroll.documentView = bookmarkGrid

        let section = NSStackView()
        section.orientation = .vertical
        // Leading, not centred: the heading lines up with the left edge of the
        // addresses below it rather than floating over the middle of them. The
        // section as a whole is still centred, by the stack that holds it.
        section.alignment = .leading
        section.spacing = 8
        section.addArrangedSubview(bookmarkHeading)
        section.addArrangedSubview(bookmarkScroll)
        section.isHidden = true
        bookmarkSection = section
        return section
    }

    /// Shows the window's marks, or hides the section when there are none.
    ///
    /// Read-only on purpose: with no file open there is nowhere to go, so a row
    /// that could be clicked would promise something it cannot do.
    func setBookmarks(_ bookmarks: [Bookmark]) {
        while bookmarkGrid.numberOfRows > 0 { bookmarkGrid.removeRow(at: 0) }
        hasBookmarks = !bookmarks.isEmpty
        guard hasBookmarks else {
            refreshLeftSections()
            return
        }

        bookmarkHeading.stringValue = bookmarks.count == 1
            ? L("1 Bookmark Here:")
            : L("%1$@ Bookmarks Here:", bookmarks.count)
        for bookmark in bookmarks {
            let address = NSTextField(labelWithString: bookmark.row.bareAddress)
            // The dump's address shape, in the bookmark colour: the same purple
            // as the mark in the gutter and the arrow on the minimap, so the
            // three read as one thing (§20.4). Bare digits, no "0x" — a column
            // of addresses does not need each one announcing it is hex.
            address.font = AppearanceSettings.font(size: 12)
            address.textColor = HexTheme.bookmarkColor
            address.alignment = .right

            // A named mark shows its name. An unnamed one shows nothing further:
            // what the list would otherwise describe it by is the row's bytes,
            // and in a window with no file open there are none to read (§20.5).
            let name = NSTextField(labelWithString: bookmark.name)
            name.font = .systemFont(ofSize: 12)
            name.textColor = .labelColor
            name.lineBreakMode = .byTruncatingTail

            bookmarkGrid.addRow(with: [address, name])
        }
        bookmarkGrid.column(at: 0).xPlacement = .trailing
        bookmarkGrid.layoutSubtreeIfNeeded()

        let wantedHeight = min(bookmarkGrid.fittingSize.height, Self.maxBookmarkListHeight)
        let wantedWidth = max(220, bookmarkGrid.fittingSize.width)
        bookmarkFittingWidth = wantedWidth
        if let height = bookmarkScrollHeight, let width = bookmarkScrollWidth {
            height.constant = wantedHeight
            width.constant = wantedWidth
        } else {
            let height = bookmarkScroll.heightAnchor.constraint(equalToConstant: wantedHeight)
            let width = bookmarkScroll.widthAnchor.constraint(equalToConstant: wantedWidth)
            NSLayoutConstraint.activate([height, width])
            bookmarkScrollHeight = height
            bookmarkScrollWidth = width
        }
        refreshLeftSections()
    }

    /// The heights the list's scroll view is pinned to — one, however many
    /// times the list has been rebuilt (for tests). A scroll view carries a few
    /// zero-constant heights of its own, so only the sizing ones are counted.
    var bookmarkListHeightsForTesting: [CGFloat] {
        bookmarkScroll.constraints
            .filter { $0.firstAttribute == .height && $0.firstItem === bookmarkScroll
                        && $0.constant > 0 }
            .map(\.constant)
    }

    /// What the list is showing, row by row (for tests).
    var bookmarkRowsForTesting: [(address: String, name: String)] {
        (0..<bookmarkGrid.numberOfRows).compactMap { row in
            let cells = bookmarkGrid.row(at: row)
            guard cells.numberOfCells >= 2,
                  let address = cells.cell(at: 0).contentView as? NSTextField,
                  let name = cells.cell(at: 1).contentView as? NSTextField else { return nil }
            return (address.stringValue, name.stringValue)
        }
    }

    /// The recent files on show, row by row — file name first (for tests).
    var recentRowsForTesting: [String] {
        recentList.arrangedSubviews.compactMap { ($0 as? NSButton)?.identifier?.rawValue }
    }

    /// Whether the recent files section is on screen at all (for tests).
    var isShowingRecentFilesForTesting: Bool { !(recentSection?.isHidden ?? true) }

    /// The width the recent list is pinned to (for tests).
    var recentListWidthForTesting: CGFloat? { recentListWidth?.constant }

    /// Clicks the nth recent row (for tests).
    func clickRecentRowForTesting(_ index: Int) {
        (recentList.arrangedSubviews[index] as? NSButton)?.performClick(nil)
    }

    /// The list's heading (for tests).
    var bookmarkHeadingForTesting: NSTextField? { bookmarkHeading }

    /// Whether the bookmarks section is on screen at all (for tests).
    var isShowingBookmarksForTesting: Bool { !(bookmarkSection?.isHidden ?? true) }

    /// The colour the addresses are drawn in (for tests).
    var bookmarkAddressColorForTesting: NSColor? {
        guard bookmarkGrid.numberOfRows > 0,
              let address = bookmarkGrid.row(at: 0).cell(at: 0).contentView as? NSTextField
        else { return nil }
        return address.textColor
    }

    /// What the bottom row's notes section says, or `nil` while there is no
    /// release to tell about (for tests).
    var releaseNotesForTesting: (heading: String, text: String)? {
        guard !(notesSection?.isHidden ?? true) else { return nil }
        return (notesHeading.stringValue, notesLabel.stringValue)
    }

    /// Whether the release notes are on screen at all (for tests).
    var isShowingReleaseNotesForTesting: Bool {
        !(notesSection?.isHidden ?? true)
    }

    /// The width the list's scroll view is pinned to (for tests) — its fitting
    /// width, or its half of the bottom row when the notes are on it too.
    var bookmarkScrollWidthForTesting: CGFloat? { bookmarkScrollWidth?.constant }

    /// The width the notes wrap at (for tests) — the half of the bottom row
    /// when the bookmarks are on it too, a paragraph's measure when they are not.
    var releaseNotesWidthForTesting: CGFloat { notesLabel.preferredMaxLayoutWidth }

    /// Announces a newer release under the version line: one line, and one click
    /// on it opens that release's page on github.com.
    ///
    /// Nothing here asks whether there *is* one. The app asks
    /// (`ReleaseSource.releaseToAnnounce(comparedTo:)`) and calls this only when
    /// the answer is a release this build is older than — a view that went
    /// looking for releases would be a view that does IO, and the landing
    /// screen is drawn again every time the last file is closed.
    func showAvailableRelease(_ release: Release) {
        releasePage = release.page
        releaseText = L("Version %1$@ is available on GitHub", release.version.text)
        releaseButton.attributedTitle = Self.releaseLineText(releaseText)
        // One phrase, not two: the tooltip used to be the bare URL while a
        // screen reader heard a sentence. The sentence is the better answer
        // for both — the button's own title already says where it goes.
        ControlHelp.describe(releaseButton,
                             L("Version %1$@ is available — open its page on GitHub",
                               release.version.text))
        releaseButton.isHidden = false
    }

    /// Tells the screen about a release: its first paragraph under the heading
    /// the release is in its case under — the build running, or one newer than
    /// it.
    ///
    /// Nothing here asks *which* release that is, any more than
    /// `showAvailableRelease` does. The app asks (`ReleaseSource`), and it is
    /// the app that knows a release without notes leaves nothing to say: the
    /// section simply stays off, and the bookmarks keep the bottom row whole.
    func showReleaseNotes(_ release: Release, isRunningBuild: Bool) {
        guard let summary = release.summary else {
            notesSection?.isHidden = true
            updateBottomRow()
            // The newer-release line may have come up on its own.
            onContentHeightChange?()
            return
        }
        notesHeading.stringValue = isRunningBuild
            ? L("What's new in version %1$@", release.version.text)
            : L("What's new in the new version %1$@", release.version.text)
        notesLabel.stringValue = summary
        notesSection?.isHidden = false
        updateBottomRow()
        onContentHeightChange?()
    }

    /// The line, drawn as a link: underlined, in the hint's own size, and in the
    /// system's link colour.
    ///
    /// That colour is the one thing the app draws text with that `AppPalette`
    /// does not name, and deliberately: the About panel's credits use it too,
    /// because what it means — "this opens somewhere else" — is the system's
    /// meaning rather than one of ours.
    private static func releaseLineText(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
    }

    /// Opens the announced release's page, in the browser, the way the About
    /// panel's links do.
    @objc private func openReleasePage() {
        guard let releasePage else { return }
        NSWorkspace.shared.open(releasePage)
    }

    /// The frame of what is seen, in this view: the stack, and the icon where
    /// it reaches above it (for tests).
    var visibleContentFrameForTesting: NSRect {
        guard var frame = contentStack?.frame else { return .zero }
        frame.size.height += iconTopOverhang
        return frame
    }

    /// What the newer-release line says and where it points, or `nil` while
    /// there is no release to announce (for tests).
    var releaseLineForTesting: (text: String, page: URL?)? {
        releaseButton.isHidden ? nil : (releaseText, releasePage)
    }

    private func updateIconSize() {
        setIconSize(Self.iconSize(forWindow: window?.frame.size))
    }

    /// The icon's point size in a window of `windowSize`: a third of its
    /// shorter side, capped at `maxIconSize`, and 96 pt with no window.
    private static func iconSize(forWindow windowSize: NSSize?) -> CGFloat {
        let shortSide = windowSize.map { min($0.width, $0.height) } ?? 0
        return shortSide > 0 ? min(shortSide / 3, maxIconSize) : 96
    }

    private func setIconSize(_ size: CGFloat) {
        guard size != currentIconSize else { return }
        currentIconSize = size
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .light)
        guard let image = NSImage(systemSymbolName: "plus.viewfinder", accessibilityDescription: L("Open File"))?
            .withSymbolConfiguration(config) else { return }
        openButton.image = image
        // SF Symbol glyphs sit inside their image with built-in padding that
        // scales with the size, so a fixed stack spacing would drift the gap
        // between the *visible* icon and the headline. Add the glyph's bottom
        // inset back so the visible gap stays `headlineGap` exactly.
        let insets = Self.visibleInsets(of: image)
        contentStack?.setCustomSpacing(Self.headlineGap + insets.bottom, after: openButton)
        // …and centre what is seen. The stack lays the button out by the
        // symbol's alignment rect, which is shorter than the image, so the
        // glyph is drawn above the stack's top edge — by the image's padding
        // over that rect, less the glyph's own padding inside the image.
        // Measured: 28 pt at a 239 pt icon, all of it taken from the air
        // above the screen.
        iconTopOverhang = max(0, image.size.height - image.alignmentRect.maxY - insets.top)
        contentCentre?.constant = (iconTopOverhang / 2).rounded()
    }

    /// The height of a window `width` wide in which the screen fits with
    /// `launchMargin` above the visible icon and below the last line, given
    /// the `chrome` the window spends above and below this view.
    ///
    /// The icon grows with the window's height, so the height is found rather
    /// than added up: each pass sizes the icon for the last pass's height and
    /// measures again. The icon gains a third of a point per point of height,
    /// so the passes close in on one height within a handful of tries.
    ///
    /// Leaves the icon at the size for that height, which is the size the
    /// window's next layout would give it anyway.
    func fittingWindowHeight(width: CGFloat, chrome: CGFloat) -> CGFloat {
        guard let contentStack else { return chrome }
        var height = chrome + 2 * Self.launchMargin
        for _ in 0..<12 {
            setIconSize(Self.iconSize(forWindow: NSSize(width: width, height: height)))
            let content = contentStack.fittingSize.height + iconTopOverhang
            let fitted = (chrome + content + 2 * Self.launchMargin).rounded(.up)
            if abs(fitted - height) < 1 { return max(fitted, height) }
            height = fitted
        }
        return height
    }

    /// The glyph's padding above and below its visible edges (in points)
    /// inside its image. SF Symbols draw the viewfinder frame with built-in
    /// padding, so the image's edges aren't the icon's visible ones. Measured
    /// by rendering the image and scanning in from each edge for the first
    /// opaque row.
    private static func visibleInsets(of image: NSImage) -> (top: CGFloat, bottom: CGFloat) {
        let width = Int(image.size.width.rounded())
        let height = Int(image.size.height.rounded())
        guard width > 0, height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: width * 4, bitsPerPixel: 32) else { return (0, 0) }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else { return (0, 0) }
        let bytesPerRow = rep.bytesPerRow
        // Row 0 is the top.
        let isOpaque = { (row: Int) in
            (0..<width).contains { col in data[row * bytesPerRow + col * 4 + 3] > 0 }
        }
        guard let first = (0..<height).first(where: isOpaque),
              let last = (0..<height).last(where: isOpaque) else { return (0, 0) }
        return (CGFloat(first), CGFloat(height - 1 - last))
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = highlighted ? 3 : 0
    }
}

// NSView already conforms to NSDraggingDestination (empty defaults); we override
// the members. Only registered destination views receive drag callbacks.
extension EmptyStateView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let paneID = sender.draggingPasteboard.draggedPaneID {
            return paneOperation(paneID, copying: sender.isCopyRequested)
        }
        guard !sender.draggingPasteboard.droppedFileURLs.isEmpty else { return [] }
        setDropHighlighted(true)
        return .copy
    }

    /// Re-read on every update, because Option pressed or released mid-drag
    /// arrives as one of these.
    ///
    /// Without an override of its own, AppKit answers every update with whatever
    /// `draggingEntered` returned: the cursor kept promising a move while the
    /// drop — which reads the modifier itself, when it happens — performed a
    /// copy. A window with nothing in it is exactly where that is hardest to
    /// notice, since it has no zones with captions to disagree with.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let paneID = sender.draggingPasteboard.draggedPaneID else {
            return sender.draggingPasteboard.droppedFileURLs.isEmpty ? [] : .copy
        }
        return paneOperation(paneID, copying: sender.isCopyRequested)
    }

    /// What dropping the pane here would do, as the cursor: the copy's + with
    /// Option, the move's arrow without it, and nothing at all when this window
    /// has nothing to offer (its own pane has nowhere else to be).
    private func paneOperation(_ paneID: UUID, copying: Bool) -> NSDragOperation {
        if draggedPaneIsCopying != copying {
            draggedPaneIsCopying = copying
            onCopyModifierChanged?(copying)
        }
        let outcome = paneDropOutcome?(paneID, copying) ?? .none
        guard outcome != .none else {
            setDropHighlighted(false)
            return []
        }
        setDropHighlighted(true)
        return copying ? .copy : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlighted(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setDropHighlighted(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDropHighlighted(false)
        if let paneID = sender.draggingPasteboard.draggedPaneID {
            onPaneDropped?(paneID, sender.isCopyRequested)
            return true
        }
        let urls = sender.draggingPasteboard.droppedFileURLs
        if !urls.isEmpty {
            DropFocus.take(after: sender, in: window)
            onOpenFiles?(urls)
        }
        return true
    }
}

/// A button that reads as a link, with the one thing a link has that text does
/// not: the pointing hand over it.
///
/// The cursor is the button's own business — a rect added by its owner would
/// have to be invalidated by its owner every time the stack above it re-laid
/// out, and a stale one shows the hand over the wrong line.
private final class LinkButton: NSButton {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
