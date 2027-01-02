import ALSplitView
import Analytics
import AppPalette
import AppKit
import HelpUI
import Localization
import MEATool
import MEPresentation
import ToolModuleKit

/// The panel: a Summary / Full Info switch — the MEA-style summary on the
/// first tab, the analysis tree (with the focused row's detail below it) on the
/// second.
///
/// It decides nothing. The summary is the pure target's `MEASummary` and the
/// tree is the curator's, both tested in the pure target; the analysis runs in
/// the session; the one zone is `MEAZones`. What is on screen comes from one
/// `show(...)` over values the panel only lays out.
@MainActor final class MEAToolViewController: NSViewController {
    /// The user picked a row in the tree, or cleared it. The value is the row's
    /// tree path — the identity a parked session keeps.
    var onSelect: (([Int]?) -> Void)?
    /// A click is about to choose a row: a step for the window's navigation
    /// history, taken before the choice changes. The arrow keys are not.
    var onWillChoose: (() -> Void)?

    /// The tree takes the keyboard (`ToolSession.focusChoice`).
    func focusTree() {
        view.window?.makeFirstResponder(outline)
    }
    /// A row was double-clicked: open it in a fragment panel. The value is the
    /// row's tree path.
    var onOpen: (([Int]) -> Void)?
    /// The user picked a tab (0 = Summary, 1 = Full Info).
    var onTabChanged: ((Int) -> Void)?
    /// The status row's Try Again was pressed, after a failed analysis.
    var onRetry: (() -> Void)?
    /// The summary went to the clipboard as text, and the screenshot as a
    /// picture. Told rather than announced here: the plate that says a copy
    /// happened is the window's, and a panel that drew its own would be a
    /// second convention for the same confirmation (`ToolHost.showNotice`).
    var onSummaryCopied: (() -> Void)?
    var onScreenshotCopied: (() -> Void)?
    /// Clear ME was pressed.
    var onClean: (() -> Void)?
    var onUnlock: (() -> Void)?

    /// The tree as it is shown, kept from one show to the next so the data
    /// source reads the same roots the last show laid out.
    private var roots: [MEANode] = []
    /// The tree the outline holds now. `roots` is the tree last given, and
    /// the detail and the tabs read it at once; the outline is reloaded in
    /// its turn among the table's changes, and until then its rows are the
    /// old tree's, so its data source answers from the old tree too. Read
    /// from the new one, a row scrolled into view mid-animation drew another
    /// node, and an opening queued by the reader resolved to a row the
    /// outline never had.
    private var shownRoots: [MEANode] = []
    /// The selected row, as its path in `roots`. Nil for nothing selected.
    private var focusPath: [Int]?
    /// The outline's item for each row, by path. An outline knows a row only
    /// by the object it was handed, so a row is one object for as long as
    /// the tree has the same shape: a re-show — a selection, names arriving —
    /// leaves the open rows open and the selected one selected. `MEANode` is
    /// a value, boxed afresh on every ask, and the outline took every reload
    /// for a new tree and opened its rows from the top.
    private var rows: [[Int]: MEAOutlineRow] = [:]
    /// How the tree moves: the same as every tool panel's outline.
    private lazy var motion: ToolOutlineMotion = {
        let motion = ToolOutlineMotion(outline: outline)
        motion.resolver = { [weak self] item in
            guard let path = (item as? MEAOutlineRow)?.path else { return { item } }
            return { self?.row(path) }
        }
        return motion
    }()
    /// The summary as it was last built — kept so a re-show with the same
    /// analysis neither rebuilds the rows nor loses the user's scroll.
    private var summaryBlocks: [MEASummaryBlock] = []
    /// The configuration as it was last built, the same way.
    private var configurationBlocks: [MEAConfigurationBlock] = []
    /// The first column is Intel's defaults: the image holds no OEM settings.
    private var isOEMConfigurationMissing = false
    /// Intel's defaults are another build's than the ME's code.
    private var isIntelConfigurationForeign = false
    /// The generation, where its map has not been checked on a dump.
    private var untriedConfigurationMajor: Int?
    /// The tab on screen.
    private var tabIndex = 0
    /// True while state is being shown — a selection the code made is not news,
    /// and without this the panel would select, publish, re-show and select
    /// again until the stack ran out.
    private var isShowingState = false

    private let tabs = NSSegmentedControl(labels: [L("Summary"), L("Configuration"), L("Full Info")],
                                          trackingMode: .selectOne,
                                          target: nil, action: nil)
    /// Taking the summary somewhere else: as text to paste into a note or a
    /// report, or as a picture of the whole of it. They sit in the tab row,
    /// against its trailing edge, and belong to the Summary tab — the tree has
    /// its own ways out (a zone, a reveal) and no one page to hand over.
    private let copyButton = NSButton()
    private let screenshotButton = NSButton()
    /// Returns the region to its factory state. In the same row, before the
    /// two copies, and on every tab; hidden on a firmware it is not for.
    private let unlockButton = ToolBadgeButton(title: L("Unlock FD"))
    private let cleanButton = ToolBadgeButton(title: L("Clear ME"))
    private lazy var summaryActions = ToolButtonRow([unlockButton, cleanButton, copyButton, screenshotButton],
                                                    spacing: 8)
    private let contentBox = NSView()
    /// The empty Summary tab: an icon over a line saying what the panel is
    /// doing, or why there is nothing to read.
    private let placeholder = NSStackView()
    private let placeholderIcon = NSImageView()
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderCaption = NSTextField(labelWithString: "")
    /// Which of the three things the empty tab is saying, kept so a zoom change
    /// can re-lay it out without the caller saying it again.
    private var placeholderState = Placeholder.waiting
    private let outline = MEOutlineView()
    private let outlineScroll = NSScrollView()
    /// The tree and its legend, as one pane of the splitter: the legend
    /// explains the rows, and opens into the tree's room rather than the
    /// detail's (`Design/ROW_MARKS.md` §6).
    private let treePane = NSView()
    let legend = ToolRowMarksLegend(panel: "MEAnalyzer", marks: MEATreeMarks.legendMarks)
    private static let rowViewIdentifier = NSUserInterfaceItemIdentifier("meaRow")
    /// The detail list in its pane, and the large view Space opens it into.
    let detailPane = ToolDetailPane()
    private var detail: ToolDetailScroll { detailPane.detail }
    private let summaryScroll = ToolDetailScroll()
    /// The Configuration tab: the same rows, one block per configuration file.
    private let configurationScroll = ToolDetailScroll()
    private weak var configurationHeader: MEAConfigurationHeader?
    private weak var floatingConfigurationTop: MEAConfigurationFloatingTop?
    private let splitter = ALSplitView()
    private let noticeLabel = NSTextField(labelWithString: "")
    private let retryButton = NSButton(title: L("Try Again"), target: nil, action: nil)
    private let progressBar = NSProgressIndicator()
    private let bottomRow = NSStackView()
    /// The panel draws at the app's zoom (`ToolPanelFont`); this tells it when
    /// the zoom moved.
    private var zoomObserver: NSObjectProtocol?

    private enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let summary = NSUserInterfaceItemIdentifier("summary")
    }

    /// What an empty Summary tab is: the analysis is running, it finished with
    /// nothing to summarise, or it did not finish. An empty tab used to say the
    /// same sentence in all three — "the summary will appear here" — which is a
    /// promise while a parse runs and a lie once one has failed. The panel is
    /// the only screen the user is looking at while the ME region is read, so
    /// this is where it says so.
    enum Placeholder {
        case waiting
        case empty
        case failed
        /// The Configuration tab of an image that *was* read: the firmware is
        /// there, and the other two tabs show it, but no configuration file was
        /// read from it — a generation with no map, or one whose files are not
        /// in the image. "No ME firmware" there contradicted the tab beside it.
        case noConfiguration
        /// The Configuration tab while the reading is still on: the settings
        /// come with the analysis, and on CSME 15 and 16 only with the file
        /// table it fetches after the first reading. Until the reading is over,
        /// an empty tab is a tab still being filled, not one that came back
        /// empty.
        case readingConfiguration

        /// The system symbol the state wears. A running analysis is the engine
        /// the panel is about; nothing found is a question; a failure is the
        /// warning that goes with the red line under the panel.
        var symbol: String {
            switch self {
            case .waiting: return "cpu"
            case .empty: return "questionmark.circle"
            case .failed: return "exclamationmark.octagon.fill"
            case .noConfiguration, .readingConfiguration: return "list.bullet.rectangle"
            }
        }

        var title: String {
            switch self {
            case .waiting: return L("Analyzing the ME firmware…")
            case .empty: return L("No ME firmware")
            case .failed: return L("The analysis did not finish")
            case .noConfiguration: return L("No configuration read")
            case .readingConfiguration: return L("Reading the configuration…")
            }
        }

        /// The second line — what the user can do with the wait, or where the
        /// rest of the answer is. A failure's reason is in the status row, in
        /// red, so the caption points at it rather than repeating it.
        var caption: String {
            switch self {
            case .waiting: return L("Reading the region and its partitions.")
            case .empty: return L("Nothing in this file reads as Intel ME firmware.")
            case .failed: return L("The line below says what went wrong.")
            case .noConfiguration:
                return L("The settings are read on CSME 11 to 16 and 18 to 21, from the configuration files the image carries.")
            case .readingConfiguration:
                return L("The settings appear when the analysis finishes.")
            }
        }
    }

    /// What each summary row's label column is wide at
    /// `ToolPanelFont.designSize` — wider than the detail list's
    /// (`detailLabelWidth`), because the summary carries long MEA labels
    /// ("TCB Security Version Number") that would otherwise truncate.
    private static let summaryLabelWidth: CGFloat = 200

    /// What each column was laid out at — a width for text at
    /// `ToolPanelFont.designSize`, scaled from there to the zoom's size. Name is
    /// the column with something to say, so it gets the rest; Summary is as wide
    /// as the longest second line a normal row puts in it ("0x126000 · 0x200").
    private static let nameWidth: CGFloat = 300
    private static let summaryWidth: CGFloat = 150
    private var columnWidthSize = ToolPanelFont.designSize

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 520))
        view.translatesAutoresizingMaskIntoConstraints = false

        configureTabs()
        configureSummaryActions()
        configureOutline()

        outlineScroll.hasVerticalScroller = true
        outlineScroll.hasHorizontalScroller = true
        outlineScroll.autohidesScrollers = true
        outlineScroll.borderType = .bezelBorder
        outlineScroll.translatesAutoresizingMaskIntoConstraints = false
        outlineScroll.documentView = outline

        // Top: the tree. Bottom: the detail. The divider is the user's to move.
        splitter.isVertical = false
        splitter.dividerThickness = 1
        splitter.translatesAutoresizingMaskIntoConstraints = false
        treePane.translatesAutoresizingMaskIntoConstraints = false
        // The list over its legend, with the legend's edges breakable against
        // a pane that is still zero-sized while the panel opens.
        legend.install(below: outlineScroll, in: treePane)
        legend.onShowMarkingsChanged = { [weak self] _ in self?.updateRowMarks() }
        splitter.addPane(treePane)
        splitter.addPane(detailPane)
        detailPane.attach(to: outline)
        detailPane.onQuickLookOpenedByUser = { Analytics.shared.record(tool: MEAToolModule.identifier, "details_expand") }
        splitter.setPaneLayout(.fill, at: 0)
        splitter.setPaneLayout(.proportional(1.0 / 3), at: 1)

        configurePlaceholder()

        contentBox.translatesAutoresizingMaskIntoConstraints = false
        contentBox.addSubview(placeholder)
        contentBox.addSubview(summaryScroll)
        contentBox.addSubview(configurationScroll)
        // Scrolled, and as high as the panel has become.
        configurationScroll.contentView.postsBoundsChangedNotifications = true
        configurationScroll.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updateFloatingConfigurationTop),
                                                   name: name, object: configurationScroll.contentView)
        }
        contentBox.addSubview(splitter)
        // The empty tab's own margins are breakable: a collapsed panel is not
        // 32 points wide, and a required pair there is one AppKit strikes out
        // to recover — taking the panel's own edge pins with it.
        let placeholderInsets = [
            placeholder.leadingAnchor.constraint(
                greaterThanOrEqualTo: contentBox.leadingAnchor, constant: 16),
            placeholder.trailingAnchor.constraint(
                lessThanOrEqualTo: contentBox.trailingAnchor, constant: -16),
        ]
        placeholderInsets.forEach { $0.priority = .defaultHigh }

        NSLayoutConstraint.activate(placeholderInsets + [
            placeholder.centerXAnchor.constraint(equalTo: contentBox.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: contentBox.centerYAnchor),
            // The summary, the configuration rows and the tree all fill the box
            // to its edges; only one is visible at a time, so overlapping
            // edge-pinned siblings are fine — visibility is the switch, not
            // geometry.
            summaryScroll.topAnchor.constraint(equalTo: contentBox.topAnchor),
            summaryScroll.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            summaryScroll.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            summaryScroll.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor),
            configurationScroll.topAnchor.constraint(equalTo: contentBox.topAnchor),
            configurationScroll.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            configurationScroll.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            configurationScroll.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor),
            splitter.topAnchor.constraint(equalTo: contentBox.topAnchor),
            splitter.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            splitter.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            splitter.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor),
        ])

        noticeLabel.font = ToolPanelFont.body()
        noticeLabel.textColor = .secondaryLabelColor
        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small
        retryButton.target = self
        retryButton.action = #selector(retryClicked)
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.addArrangedSubview(noticeLabel)
        bottomRow.addArrangedSubview(retryButton)

        view.addSubview(tabs)
        view.addSubview(summaryActions)
        view.addSubview(contentBox)
        view.addSubview(bottomRow)

        let barWidth = progressBar.widthAnchor.constraint(equalToConstant: 150)
        barWidth.priority = .defaultHigh
        // Clear of the tabs, and giving way before them: the switch is what the
        // row is for.
        let clearOfTabs = summaryActions.leadingAnchor.constraint(
            greaterThanOrEqualTo: tabs.trailingAnchor, constant: 8
        )
        clearOfTabs.priority = .defaultHigh
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),

            clearOfTabs,
            summaryActions.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            summaryActions.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),

            contentBox.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
            contentBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            contentBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            contentBox.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -6),

            bottomRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            bottomRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            bottomRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            barWidth,
        ])

        zoomObserver = ToolPanelFont.observeZoom(whileShowing: view) { [weak self] in
            self?.applyPanelFont()
        }
        selectTab(tabIndex)
    }

    deinit {
        if let zoomObserver {
            NotificationCenter.default.removeObserver(zoomObserver)
        }
    }

    /// The empty tab's icon and two lines, stacked and centred. The icon is a
    /// system symbol, so it follows the theme and the accessibility weights on
    /// its own; a build of macOS without one just shows the words.
    private func configurePlaceholder() {
        placeholderIcon.imageScaling = .scaleProportionallyUpOrDown
        placeholderIcon.contentTintColor = .tertiaryLabelColor
        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false

        for label in [placeholderTitle, placeholderCaption] {
            label.alignment = .center
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            // A sentence in the middle of the panel must not be what decides
            // how narrow the panel can be dragged: it gives its width up and
            // takes another line instead. Without this the caption's own
            // length became the panel's minimum width, and the tree and the
            // detail beside it were laid out for a panel wider than the one
            // on screen.
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        placeholderTitle.textColor = .secondaryLabelColor
        placeholderCaption.textColor = .tertiaryLabelColor

        placeholder.orientation = .vertical
        placeholder.alignment = .centerX
        placeholder.spacing = 4
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.addArrangedSubview(placeholderIcon)
        placeholder.setCustomSpacing(10, after: placeholderIcon)
        placeholder.addArrangedSubview(placeholderTitle)
        placeholder.addArrangedSubview(placeholderCaption)

        applyPlaceholder()
    }

    /// Says what the empty Summary tab is showing. The three states are the
    /// three ways there can be no summary, and the panel is told which by the
    /// module that knows — a parse starting, one ending with nothing, one
    /// failing.
    func setPlaceholder(_ state: Placeholder) {
        placeholderState = state
        applyPlaceholder()
        // A parse starting is news for what is on screen, not only for what the
        // placeholder says: it is told before any roots arrive, and the tab it
        // is standing in for is whichever one is open.
        selectTab(tabIndex)
    }

    /// What the placeholder says on the tab that is open. The module's state
    /// is about the analysis; on the Configuration tab an analysis that found
    /// firmware but no configuration is a different answer from one that
    /// found no firmware at all — and while the reading is still on, neither
    /// is an answer yet: the tab says it is being read.
    private var shownPlaceholder: Placeholder {
        guard tabIndex == 1 else { return placeholderState }
        let analysed = !summaryBlocks.isEmpty || !roots.isEmpty
        switch placeholderState {
        case .waiting:
            return .readingConfiguration
        case .empty where analysed:
            return isBusy ? .readingConfiguration : .noConfiguration
        default:
            return placeholderState
        }
    }

    /// The placeholder as the state and the current zoom make it. The icon is
    /// sized off the panel's type rather than fixed, so it stays the same
    /// weight beside the words at every zoom.
    private func applyPlaceholder() {
        let placeholderState = shownPlaceholder
        let side = (ToolPanelFont.size * 3).rounded()
        let icon = NSImage(systemSymbolName: placeholderState.symbol,
                           accessibilityDescription: placeholderState.title)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: side, weight: .regular)
            )
        // Re-stated: the configuration hands back a new image, and what it
        // carries over is not promised. The description is what the state is
        // called, so a screen reader says the same thing the words below do.
        icon?.accessibilityDescription = placeholderState.title
        placeholderIcon.image = icon
        placeholderIcon.isHidden = icon == nil

        placeholderTitle.font = ToolPanelFont.body(weight: .semibold)
        placeholderTitle.stringValue = placeholderState.title
        placeholderCaption.font = ToolPanelFont.body()
        placeholderCaption.stringValue = placeholderState.caption
    }

    private func configureTabs() {
        tabs.controlSize = .small
        tabs.font = .systemFont(ofSize: 10)
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0
        tabs.translatesAutoresizingMaskIntoConstraints = false
        // The switch keeps its own width whatever else is in the row.
        tabs.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// The glyph each of the summary's two ways out wears — on its own button
    /// and on the notice that confirms the copy. One sign for one action, so
    /// the plate that appears after a click is recognisably about the control
    /// that was clicked; named here rather than written twice so the button and
    /// the plate cannot come to wear different ones.
    static let copySummaryGlyph = "doc.on.doc"
    static let copyScreenshotGlyph = "camera"
    static let cleanGlyph = "eraser"

    /// The tab row's actions: the Summary tab's rows as text to paste and the
    /// whole page as a picture, as icons, and on every tab unlocking the
    /// descriptor and cleaning the region, badges with the words.
    private func configureSummaryActions() {
        for (button, symbol, name, action) in [
            (copyButton, Self.copySummaryGlyph, L("Copy Summary"), #selector(copySummary)),
            (screenshotButton, Self.copyScreenshotGlyph, L("Copy Screenshot"), #selector(copyScreenshot)),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
            button.imagePosition = .imageOnly
            // The panel's own close button's treatment: a plain symbol in the
            // chrome's colour, not a control with a box around it.
            button.bezelStyle = .inline
            button.controlSize = .small
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            ControlHelp.describe(button, name)
            button.target = self
            button.action = action
        }

        // help: panel.me.unlock
        unlockButton.target = self
        unlockButton.action = #selector(unlockClicked)
        summaryActions.setShown(unlockButton, false)
        // help: panel.me.clean
        cleanButton.target = self
        cleanButton.action = #selector(cleanClicked)
        summaryActions.setShown(cleanButton, false)
    }

    /// Re-reads the panel's type size and puts everything on screen at it: the
    /// tree's rows and header, and the summary/detail rows — which are views
    /// built per field, so they have to be rebuilt rather than restyled.
    private func applyPanelFont() {
        noticeLabel.font = ToolPanelFont.body()
        applyPlaceholder()
        ToolPanelTable.apply(to: outline)
        applyColumnWidths()
        motion.enqueue(animated: false) { [weak self] in self?.outline.reloadData() }
        renderSummary()
        // The configuration tab's rows are built per field too, so they are
        // rebuilt at the new size the same way — and not at all where there are
        // none, which would take the empty tab's own words away.
        if !configurationBlocks.isEmpty { renderConfiguration() }
        renderDetail(focusPath.flatMap { MEATree.node(at: $0, in: roots) })
    }

    private func applyColumnWidths() {
        let size = ToolPanelFont.size
        guard size != columnWidthSize else { return }
        ToolPanelTable.scaleColumnWidths(of: outline, by: size / columnWidthSize)
        columnWidthSize = size
    }

    private func configureOutline() {
        outline.style = .inset
        // An opened row's indentation comes out of the Name column rather than
        // widening it, so the tree keeps inside its scroll view and the inset
        // style's margins stay on screen — as in the UEFI tree.
        outline.autoresizesOutlineColumn = false
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = false
        outline.allowsColumnReordering = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(rowDoubleClicked)
        _ = motion   // takes the outline's held keys

        let name = NSTableColumn(identifier: Column.name)
        name.title = L("Name")
        name.width = Self.nameWidth
        name.resizingMask = [.autoresizingMask, .userResizingMask]
        outline.addTableColumn(name)
        outline.outlineTableColumn = name

        let summary = NSTableColumn(identifier: Column.summary)
        summary.title = ""
        summary.width = Self.summaryWidth
        summary.resizingMask = .userResizingMask
        outline.addTableColumn(summary)

        ToolPanelTable.apply(to: outline)
        applyColumnWidths()
    }

    /// Which content the selected tab shows: the summary for Summary, the
    /// configuration rows for Configuration, the tree (with its detail below)
    /// for Full Info — and, for any of them with nothing in it yet, the
    /// placeholder saying why. A tab is empty for the same reasons on every
    /// side, and while the ME region is being read an empty tree is a wait, not
    /// an answer; an empty outline with a spinner under it said nothing about
    /// which.
    private func selectTab(_ index: Int) {
        tabIndex = index
        let showTree = index == 2 && !roots.isEmpty
        let showSummary = index == 0 && !summaryBlocks.isEmpty
        let showConfiguration = index == 1 && !configurationBlocks.isEmpty
        splitter.isHidden = !showTree
        summaryScroll.isHidden = !showSummary
        configurationScroll.isHidden = !showConfiguration
        updateFloatingConfigurationTop()
        if !showConfiguration { closeSettingHelp() }
        placeholder.isHidden = showSummary || showTree || showConfiguration
        // Nothing to copy and nothing to picture until the summary is up.
        summaryActions.setShown(copyButton, showSummary)
        summaryActions.setShown(screenshotButton, showSummary)
        tabs.selectedSegment = index
        // The words depend on the tab as well as on the state.
        if !placeholder.isHidden { applyPlaceholder() }
    }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        let views = ["summary", "configuration", "full_info"]
        if views.indices.contains(sender.selectedSegment) {
            Analytics.shared.record(tool: MEAToolModule.identifier, "view", option: views[sender.selectedSegment])
        }
        selectTab(sender.selectedSegment)
        onTabChanged?(sender.selectedSegment)
    }

    @objc private func retryClicked() {
        onRetry?()
    }

    // MARK: - Cleaning the region

    @objc private func cleanClicked() {
        Analytics.shared.record(tool: MEAToolModule.identifier, "clean")
        onClean?()
    }

    /// Whether the firmware is one the cleaning is for, and whether it can be
    /// started now: not on a clean region or a read-only file, nor while one is
    /// being worked out.
    func showClean(offered: Bool, isClean: Bool, enabled: Bool) {
        summaryActions.setShown(cleanButton, offered)
        cleanButton.isEnabled = enabled
        ControlHelp.describe(cleanButton, name: L("Clear ME"), tooltip: isClean
            ? L("The region is already clean: it holds no data of a board.")
            : L("Return the ME region to its factory state"))
    }

    @objc private func unlockClicked() {
        Analytics.shared.record(tool: MEAToolModule.identifier, "unlock")
        onUnlock?()
    }

    /// `availability` is nil until it is known.
    func showUnlock(_ availability: MEADescriptorUnlock.Availability?, enabled: Bool) {
        summaryActions.setShown(unlockButton, availability != nil
                                && availability != MEADescriptorUnlock.Availability.none)
        unlockButton.isEnabled = enabled
        ControlHelp.describe(unlockButton, name: L("Unlock FD"), tooltip: availability == .alreadyUnlocked
            ? L("Access to all flash regions is already open, and the ME configuration does not set EOM on First Boot.")
            : L("Open the region access rights in the flash descriptor and turn off EOM on First Boot"))
    }

    // MARK: - Taking the summary away

    /// The summary as rich text on the clipboard: headings bold, each row a
    /// label and its value on one tabbed line, so it pastes into a note or a
    /// report as the table it is on screen rather than as a run-on paragraph.
    /// An `NSAttributedString` carries both spellings — the RTF and the plain
    /// text under it — so a plain-text field gets a readable version for free.
    ///
    /// The session is told afterwards, and only if the pasteboard took it: the
    /// plate says the summary is on the clipboard, and a copy that failed is
    /// not something to say happened.
    @objc func copySummary() {
        guard !summaryBlocks.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([Self.richText(of: summaryBlocks)]) else { return }
        onSummaryCopied?()
    }

    /// A picture of the whole summary on the clipboard — all of it, not the
    /// part that happens to be scrolled into view: the document view is as tall
    /// as its rows, and that is what is cached.
    @objc func copyScreenshot() {
        guard !summaryBlocks.isEmpty, let image = summaryPicture() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([image]) else { return }
        onScreenshotCopied?()
    }

    /// A picture of the summary's rows, drawn whole and cropped to them.
    ///
    /// The rows rather than the list they scroll in: the list is as wide as the
    /// panel and at least as tall as the visible area, so picturing it would
    /// hand over the summary in the middle of a field of empty background.
    /// `cacheDisplay` draws a view and everything under it whatever an ancestor
    /// clips, so the rows below the fold come too.
    ///
    /// Nil when there is nothing laid out to draw — a panel that has never been
    /// on screen has no size.
    func summaryPicture() -> NSImage? {
        let rows = summaryScroll.content
        let bounds = rows.bounds
        guard bounds.width >= 1, bounds.height >= 1,
              let cache = rows.bitmapImageRepForCachingDisplay(in: bounds)
        else { return nil }
        rows.cacheDisplay(in: bounds, to: cache)
        let cached = NSImage(size: bounds.size)
        cached.addRepresentation(cache)

        let margin: CGFloat = 10
        let size = NSSize(width: bounds.width + margin * 2, height: bounds.height + margin * 2)
        let picture = NSImage(size: size)
        picture.lockFocus()
        // Under the theme the rows were *drawn* in, not the one that happens to
        // be current here. A dark panel's rows are pale, and a background
        // resolved outside its appearance comes back the light one — pale text
        // on white, which is a picture of nothing.
        summaryScroll.effectiveAppearance.performAsCurrentDrawingAppearance {
            // The rows draw no background of their own; the list behind them
            // does. Without it the picture would paste as text on nothing.
            (summaryScroll.drawsBackground ? summaryScroll.backgroundColor : .textBackgroundColor)
                .setFill()
            NSRect(origin: .zero, size: size).fill()
            cached.draw(in: NSRect(x: margin, y: margin,
                                   width: bounds.width, height: bounds.height))
        }
        picture.unlockFocus()
        return picture
    }

    /// The blocks as one attributed string. The label column is a tab stop
    /// rather than padding, so the values line up in whatever font the reader's
    /// document is in.
    static func richText(of blocks: [MEASummaryBlock]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let size = ToolPanelFont.size
        let rowStyle = NSMutableParagraphStyle()
        rowStyle.tabStops = [NSTextTab(textAlignment: .left, location: size * 16)]
        rowStyle.defaultTabInterval = size * 16
        rowStyle.headIndent = size * 16

        for block in blocks {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            if let title = block.title {
                text.append(NSAttributedString(string: title + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: size + 1, weight: .semibold),
                ]))
            }
            for row in block.rows {
                text.append(NSAttributedString(string: row.label + "\t", attributes: [
                    .font: NSFont.systemFont(ofSize: size),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: rowStyle,
                ]))
                // The words and the weight the panel gives the row.
                let value = row.value.text
                let emphasized = row.isEmphasized
                text.append(NSAttributedString(string: value + "\n", attributes: [
                    .font: value.hasPrefix("0x")
                        ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                        : NSFont.systemFont(ofSize: size, weight: emphasized ? .bold : .regular),
                    .foregroundColor: row.tone.color,
                    .paragraphStyle: rowStyle,
                ]))
            }
        }
        return text
    }

    // MARK: - A parse's progress

    func showBusy() {
        guard !isBusy else { return }
        progressBar.startAnimation(nil)
        bottomRow.addArrangedSubview(progressBar)
        if !placeholder.isHidden { applyPlaceholder() }
    }

    func endBusy() {
        guard isBusy else { return }
        progressBar.stopAnimation(nil)
        bottomRow.removeArrangedSubview(progressBar)
        progressBar.removeFromSuperview()
        // An empty Configuration tab was "being read"; it is now an answer.
        if !placeholder.isHidden { applyPlaceholder() }
    }

    /// A reading is on: the bar under the panel is up.
    private var isBusy: Bool { progressBar.superview != nil }

    /// A line under the content — what happened, or what to do next.
    func say(_ text: String, asProblem: Bool = false) {
        noticeLabel.stringValue = text
        noticeLabel.textColor = asProblem ? SemanticColors.bad : SemanticColors.quiet
    }

    /// Show or hide the status row's Try Again, for a failure the user can act
    /// on (an offline database fetch, a rate limit).
    func showRetry(_ shown: Bool) {
        retryButton.isHidden = !shown
    }

    /// Everything the panel shows, in one call.
    ///
    /// The table itself changes in its turn among the outline's changes
    /// (`ToolOutlineMotion`): a row opening is not reloaded under. A tree of
    /// the same shape — the same analysis re-shown, names arriving — keeps
    /// its rows, so what is open stays open; only what the rows say is drawn
    /// again.
    ///
    /// `freshTree` is another analysis — another file, a new reading — whose
    /// rows open afresh, as the FIT table's do for another file; within one
    /// analysis only a tree of another shape does.
    func show(roots: [MEANode], focusPath: [Int]?, tab: Int, freshTree: Bool = false) {
        self.roots = roots
        self.focusPath = focusPath
        selectTab(tab)
        renderDetail(focusPath.flatMap { MEATree.node(at: $0, in: roots) })

        motion.enqueue(animated: false) { [weak self] in
            guard let self else { return }
            self.isShowingState = true
            defer { self.isShowingState = false }
            let reshaped = freshTree || MEATree.shape(of: roots) != MEATree.shape(of: self.shownRoots)
            self.shownRoots = roots
            if reshaped { self.rows.removeAll() }
            if reshaped {
                self.outline.reloadData()
            } else {
                self.outline.reloadData(
                    forRowIndexes: IndexSet(integersIn: 0..<self.outline.numberOfRows),
                    columnIndexes: IndexSet(integersIn: 0..<self.outline.numberOfColumns))
            }
            self.updateRowMarks()
            self.selectFocus()
        }
    }

    /// A new focus, and nothing else: the detail is drawn for it. The tree is
    /// not shown again — the selection is already where the reader put it,
    /// and reloading the rows under a click took it away.
    func showFocus(_ focusPath: [Int]?) {
        self.focusPath = focusPath
        renderDetail(focusPath.flatMap { MEATree.node(at: $0, in: roots) })
        motion.enqueue(animated: false) { [weak self] in
            guard let self else { return }
            self.isShowingState = true
            defer { self.isShowingState = false }
            self.selectFocus()
        }
    }

    /// Opens the way to the focus and selects it, or selects nothing.
    private func selectFocus() {
        guard let path = focusPath, MEATree.node(at: path, in: shownRoots) != nil else {
            if outline.selectedRow >= 0 { outline.deselectAll(nil) }
            return
        }
        expandPath(to: path)
        let index = outline.row(forItem: row(path))
        guard index >= 0 else { return }
        if outline.selectedRow != index {
            outline.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        outline.scrollRowToVisible(index)
    }

    /// The outline's item for the row at `path`, the same object every time.
    private func row(_ path: [Int]) -> MEAOutlineRow {
        if let row = rows[path] { return row }
        let row = MEAOutlineRow(path)
        rows[path] = row
        return row
    }

    private func node(_ item: Any?) -> MEANode? {
        (item as? MEAOutlineRow).flatMap { MEATree.node(at: $0.path, in: shownRoots) }
    }

    /// Expands each ancestor of the row so its row is on screen, like the UEFI
    /// tool re-opens the path to the node it is re-showing.
    private func expandPath(to path: [Int]) {
        guard !path.isEmpty else { return }
        for depth in 0..<path.count {
            let prefix = Array(path.prefix(depth + 1))
            guard let node = MEATree.node(at: prefix, in: shownRoots) else { return }
            // The last step is the row itself; its ancestors above are expanded.
            let item = row(prefix)
            if depth < path.count - 1, !node.children.isEmpty,
               outline.row(forItem: item) >= 0, !outline.isItemExpanded(item) {
                motion.panelExpands { outline.expandItem(item) }
            }
        }
    }

    // MARK: - Summary

    /// Hands the Summary tab the analysis's blocks. A re-show with the same
    /// blocks — a selection move, a parked restore that re-parsed the same
    /// file — changes nothing, so the user's scroll survives; a *different*
    /// summary (a fresh analysis, or none after a failure) is rebuilt and, when
    /// there is something to read, read from the top.
    func showSummary(_ blocks: [MEASummaryBlock]) {
        guard blocks != summaryBlocks else { return }
        summaryBlocks = blocks
        renderSummary()
        selectTab(tabIndex)
        if !blocks.isEmpty {
            summaryScroll.documentView?.scroll(.zero)
        }
    }

    /// The Configuration tab's blocks, fed and kept the way the summary's are.
    func showConfiguration(_ blocks: [MEAConfigurationBlock], isOEMMissing: Bool = false,
                           isIntelForeign: Bool = false, untriedMajor: Int? = nil) {
        guard blocks != configurationBlocks || isOEMMissing != isOEMConfigurationMissing
                || isIntelForeign != isIntelConfigurationForeign
                || untriedMajor != untriedConfigurationMajor else { return }
        configurationBlocks = blocks
        isOEMConfigurationMissing = isOEMMissing
        isIntelConfigurationForeign = isIntelForeign
        untriedConfigurationMajor = untriedMajor
        renderConfiguration()
        selectTab(tabIndex)
        if !blocks.isEmpty {
            configurationScroll.documentView?.scroll(.zero)
        }
    }

    /// Rebuilds the summary's rows — the blocks `showSummary` last accepted,
    /// at the current zoom. Only label and value texts: the values come
    /// pre-formatted from `MEASummary`, so nothing is decided here.
    ///
    /// A block is one `ToolFieldList` — the same rows the UEFI Structure and
    /// this panel's own detail are drawn with — under the block's heading. The
    /// list is what gives a reader the selection: a drag down the rows takes a
    /// band of them, ⌘A the block, and ⌘C copies it with a tab between a name
    /// and its value, which a summary pasted into a report wants.
    private func renderSummary() {
        let stack = summaryScroll.content
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        summaryScroll.placeholder.isHidden = true

        for (index, block) in summaryBlocks.enumerated() {
            // A real gap before each block after the first (the table needs no
            // title, the messages block does — and both read better apart).
            if index > 0, let last = stack.arrangedSubviews.last {
                stack.setCustomSpacing(14, after: last)
            }
            if let title = block.title {
                let heading = NSTextField(labelWithString: title)
                heading.font = ToolPanelFont.title()
                heading.translatesAutoresizingMaskIntoConstraints = false
                stack.addArrangedSubview(heading)
            }
            guard !block.rows.isEmpty else { continue }
            let rows = ToolFieldList(
                fields: block.rows.map(Self.summaryField),
                nameWidth: ToolPanelFont.scaled(Self.summaryLabelWidth))
            stack.addArrangedSubview(rows)
            // As wide as the list itself, so a long value has a column to wrap
            // inside rather than a line to run off the side of.
            rows.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    /// Rebuilds the Configuration tab's rows: one block per configuration
    /// file, each setting with the two copies of the file it lives in side by
    /// side.
    ///
    /// The rows are the shared detail list's (`ToolFieldList`), as the Summary
    /// tab's are — a row that draws its own texts, selected the way a text
    /// view's is, copied with a tab between the setting and each of its two
    /// copies — with a row's *second value* being the column the detail list
    /// does not otherwise carry. So the tab reads as a table and behaves as a
    /// list: the two columns line up down the page, and a drag across the rows
    /// takes a band of them.
    ///
    /// The name column is one width for every list in the tab, and so are the
    /// two value columns — which is what makes the columns of one file line up
    /// with the columns of the next, and with the heading row above them.
    ///
    /// Where the two copies of a setting disagree, **the file system's value**
    /// is drawn bold — the one emphasis the tab uses, and no colour: it is the
    /// state in force, the build's copy beside it is what the row was meant to
    /// be, and a setting the platform rewrote is not a fault, so the palette's
    /// greens and browns stay out of it. A value one copy does not carry is not
    /// a disagreement — an image nobody has booted has one column and no
    /// argument — and is drawn as the quiet dash it is.
    private func renderConfiguration() {
        // The rows are about to go, and with them the button a setting's
        // popover hangs off: one left open would point at nothing.
        closeSettingHelp()
        let stack = configurationScroll.content
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        floatingConfigurationTop?.removeFromSuperview()
        configurationScroll.placeholder.isHidden = true

        let columns = configurationColumns
        var notices: [String] = []
        if let major = untriedConfigurationMajor {
            notices.append(MEAText.configurationUntried(major: major, in: Localization.appLanguage))
        }
        if isIntelConfigurationForeign {
            notices.append(MEAText.configurationIntelForeign(in: Localization.appLanguage))
        }
        if isOEMConfigurationMissing {
            notices.append(MEAText.configurationOEMMissing(hasIntelColumn: columns.fitc,
                                                           in: Localization.appLanguage))
        }
        let nameWidth = ToolFieldList.nameWidth(
            for: configurationBlocks.flatMap { $0.rows.map(\.name) },
            // Every name has to fit beside the `?` on the rows that carry one,
            // which is what keeps the column of buttons straight down the tab.
            reservingHelp: configurationBlocks.contains { block in
                block.rows.contains { $0.help != nil }
            })
        placeConfigurationTop(notices, columns, nameWidth: nameWidth, in: stack)
        for (index, block) in configurationBlocks.enumerated() {
            // The first block sits right under the column names, which is a
            // nearer relation than the next block is to the one before it.
            if let last = stack.arrangedSubviews.last {
                stack.setCustomSpacing(index == 0 ? 12 : 14, after: last)
            }
            stack.addArrangedSubview(Self.configurationFileHeading(block))
            let rows = ToolFieldList(
                fields: block.rows.map { row in
                    .init(label: row.name,
                          // Where the copies disagree, only the file system's
                          // value is drawn bold: it is the state in force, and
                          // the build's copy is what the row was meant to be.
                          value: Self.configurationCell(columns.first(row),
                                                        differs: false,
                                                        quiet: row.disabled
                                                            || (!columns.fitc && row.isMFSEncrypted)),
                          second: columns.compares
                              ? Self.configurationCell(row.mfs, differs: row.differs,
                                                       quiet: row.disabled || row.isMFSEncrypted)
                              : nil,
                          // The tool's own words about the setting, where it
                          // has them: the `?` beside the name opens them, with
                          // the identifier the row does not show at the top.
                          // A row with a condition and no help has the
                          // `?` too: the condition is the answer its name
                          // has no room for.
                          help: (row.help != nil || row.note != nil) ? FieldHelp(
                              identifier: row.identifier,
                              text: row.help ?? "",
                              note: row.note,
                              buttonName: L("Setting help"),
                              buttonTooltip: L("Show what Flash Image Tool says about this setting")) : nil)
                },
                nameWidth: nameWidth)
            rows.onHelp = { [weak self] help, anchor in
                Analytics.shared.record(tool: MEAToolModule.identifier, "setting_info")
                self?.settingHelpPopover?.close()
                self?.settingHelpPopover = MEASettingHelpPopover.show(help, from: anchor)
            }
            place(rows, in: stack)
        }
    }

    /// The popover a setting's `?` opened, kept so the next one can close it —
    /// a transient popover closes itself on a click elsewhere, and one left
    /// open behind the next is two popovers over one tab. Weak: a closed
    /// popover lets go of itself (`HelpPopoverController`), and this must not
    /// be what keeps it.
    private weak var settingHelpPopover: MEASettingHelpPopover?

    /// Closes a setting's popover, where one is open — when its rows are
    /// rebuilt, and when the tab it belongs to goes off screen.
    private func closeSettingHelp() {
        settingHelpPopover?.close()
        settingHelpPopover = nil
    }

    /// Which of the tab's two value columns carry anything at all in this
    /// render. A copy the image does not carry in *any* file — no OEM
    /// Configuration partition at all, or a file system nobody could read — is
    /// not a column of dashes: the tab then names the one copy it has, in the
    /// one value column the rows have.
    private var configurationColumns: ConfigurationColumns {
        ConfigurationColumns(
            isOEMMissing: isOEMConfigurationMissing,
            fitc: configurationBlocks.contains { block in
                block.rows.contains { $0.fitc != nil }
            },
            mfs: configurationBlocks.contains { block in
                block.rows.contains { $0.mfs != nil }
            })
    }

    /// Which of the two value columns carry values, and what the first of them
    /// is.
    private struct ConfigurationColumns {
        let isOEMMissing: Bool
        let fitc: Bool
        let mfs: Bool

        /// Whether the tab shows the two copies side by side — both of them
        /// present somewhere in this image.
        var compares: Bool { fitc && mfs }

        /// What the first value column shows: the build's copy where the image
        /// carries one, the file system's where it is the only one there is.
        func first(_ row: MEAConfigurationRow) -> String? { fitc ? row.fitc : row.mfs }

        /// What the value columns are called, and what each holds.
        var names: [MEAConfigurationHeader.Column] {
            let language = Localization.appLanguage
            let platform = MEAConfigurationHeader.Column(
                name: MEAText.configurationMFS(in: language), detail: MEAText.configurationMFSDetail(in: language))
            guard fitc else { return [platform] }
            let build = isOEMMissing
                ? MEAConfigurationHeader.Column(name: MEAText.configurationIntel(in: language),
                                                detail: MEAText.configurationIntelDetail(in: language))
                : MEAConfigurationHeader.Column(name: MEAText.configurationFITC(in: language),
                                                detail: MEAText.configurationFITCDetail(in: language))
            return mfs ? [build, platform] : [build]
        }
    }

    /// A block of the tab — a file's heading or its rows — into the list, as
    /// wide as the list itself, which is what gives the rows their width to
    /// divide into columns.
    private func place(_ row: NSView, in stack: NSStackView) {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    /// A file's heading: MFIT's own name for it in bold, and where it lives and
    /// how long it is in the ordinary weight — one line, so the two read as one
    /// heading rather than as a title with a subtitle under it.
    private static func configurationFileHeading(_ block: MEAConfigurationBlock) -> NSTextField {
        let heading = NSTextField(labelWithString: "")
        let text = NSMutableAttributedString(
            string: block.alias, attributes: [.font: ToolPanelFont.title()])
        text.append(NSAttributedString(
            string: " " + block.detail,
            attributes: [.font: ToolPanelFont.body(), .foregroundColor: NSColor.secondaryLabelColor]))
        heading.attributedStringValue = text
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        heading.translatesAutoresizingMaskIntoConstraints = false
        return heading
    }

    /// The tab's top: the warnings and the column names, in the list and once
    /// more over it for as long as the rows are scrolled.
    private func placeConfigurationTop(_ notices: [String], _ columns: ConfigurationColumns, nameWidth: CGFloat,
                                       in stack: NSStackView) {
        func banner() -> ToolNoticeBanner? { notices.isEmpty ? nil : ToolNoticeBanner(notices) }
        func header() -> MEAConfigurationHeader {
            MEAConfigurationHeader(parameter: MEAText.configurationParameter(in: Localization.appLanguage),
                                   columns: columns.names, nameWidth: nameWidth)
        }
        let listBanner = banner()
        if let listBanner {
            place(listBanner, in: stack)
            stack.setCustomSpacing(MEAConfigurationFloatingTop.bannerSpacing, after: listBanner)
        }
        let inList = header()
        place(inList, in: stack)

        let overBanner = banner()
        let floating = MEAConfigurationFloatingTop(banner: overBanner, header: header(), over: configurationScroll)
        floating.isHidden = true
        contentBox.addSubview(floating, positioned: .above, relativeTo: configurationScroll)
        floating.pin()
        configurationHeader = inList
        floatingConfigurationTop = floating
        // Laid out anew: rebuilt, or as wide as the panel has become.
        for view in [listBanner, inList, overBanner, floating].compactMap({ $0 as NSView? }) {
            view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateFloatingConfigurationTop),
                name: NSView.frameDidChangeNotification, object: view)
        }
    }

    /// The floating top is up from where the list's own column names would
    /// leave the place they have in it.
    @objc private func updateFloatingConfigurationTop() {
        guard let header = configurationHeader, let floating = floatingConfigurationTop else { return }
        let visible = configurationScroll.contentView
        let names = floating.fitNames()
        // Half a point: the two are laid out apart, and rounded.
        let isInSight = visible.convert(header.bounds, from: header).minY - visible.bounds.minY >= names - 0.5
        let hides = configurationScroll.isHidden || isInSight
        if floating.isHidden != hides { floating.isHidden = hides }
        // The scroller begins under what lies over the rows.
        let covered = hides ? 0 : floating.frame.height
        if configurationScroll.scrollerInsets.top != covered { configurationScroll.scrollerInsets.top = covered }
        // A page is what is seen of the rows, not what is covered of them, and
        // a row cut off at its end is whole on the next.
        configurationScroll.verticalPageScroll = covered + ToolPanelFont.rowHeight
    }

    /// One value cell of a row. Where the two copies of a file disagree, the
    /// **file system's** value — the second column — is drawn bold, in the
    /// ordinary colour: it is the state in force, the emphasis carries no
    /// verdict, and the build's copy beside it stays plain so the eye lands on
    /// what the board holds. A value one copy does not carry is the quiet
    /// dash, in the colour of a thing that is not there. A setting the tool
    /// switches off is quiet too, value and all: the value is in the file and
    /// does nothing, and the row's name says what did it.
    private static func configurationCell(_ text: String?, differs: Bool,
                                          quiet: Bool = false) -> NSAttributedString {
        guard let text else {
            return NSAttributedString(
                string: MEAText.configurationAbsent,
                attributes: [.font: ToolPanelFont.body(),
                             .foregroundColor: NSColor.tertiaryLabelColor])
        }
        return NSAttributedString(
            string: text,
            attributes: [.font: ToolPanelFont.body(weight: differs && !quiet ? .semibold : .regular),
                         .foregroundColor: quiet ? NSColor.tertiaryLabelColor
                                                 : NSColor.labelColor])
    }

    /// One Summary row as a field of the shared detail list: the label, and the
    /// value drawn as the row's tone asks. A verdict is the answer in the
    /// row's tone and what it was read from in brackets in the ordinary font
    /// and colour — the tone is the verdict's, and the evidence beside it must
    /// not borrow it; a status value is bold and coloured, with the tick a
    /// passed check carries, all of it from the tone, which is the same
    /// rendering the tree's detail and the UEFI Structure's use; a
    /// `.comingSoon` value is drawn grey, the shape of a row the engine will
    /// answer once the bridge reaches it, and so is a `.pending` one, which
    /// the reading under way will answer.
    private static func summaryField(_ row: MEASummaryRow) -> ToolFieldList.Field {
        let text = row.value.text
        switch row.value {
        case .verdict(let verdict, let evidence):
            return .init(label: row.label,
                         value: row.tone.attributedValue(verdict, evidence: evidence))
        case .value:
            return .init(label: row.label, value: row.tone.attributedValue(text))
        case .comingSoon, .pending:
            return .init(label: row.label, value: NSAttributedString(
                string: text,
                attributes: [.font: ToolPanelFont.body(),
                             .foregroundColor: NSColor.secondaryLabelColor]))
        }
    }

    /// Rebuilds the detail list from the focused row's own fields.
    ///
    /// One `ToolFieldList` — the rows the UEFI Structure's detail is drawn
    /// with — so a bench selects and copies them here as it does there.
    private func renderDetail(_ focus: MEANode?) {
        // What the `?` in the list's corner explains: the glossary entry the
        // curator gave this row. Set before the early return as well, so a row
        // with no fields — an empty section — still offers the paragraph that
        // says what such a row *is*.
        detail.setTerm(focus?.helpTerm)
        guard let focus, !focus.fields.isEmpty else {
            detail.showPlaceholder(focus == nil
                ? L("Select a row to see what it is.")
                : L("Nothing more to show for this row."))
            return
        }
        // The engine's field names run long — "systemHeaderCRCValid",
        // "matchesMFSDictionary" — and `showRows` sizes the name column to
        // them. A value that carries a status is drawn by its tone, with its
        // evidence in brackets after it, as the Summary's verdict rows carry
        // theirs: one call (`ToolValueTone.attributedValue(_:evidence:)`), so
        // the two cannot come apart.
        detail.showRows(subject: focus.title, title: focus.title, fields: focus.fields.map {
            .init(label: $0.label, value: $0.tone.attributedValue($0.value, evidence: $0.evidence))
        })
    }
}

extension MEAToolViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard !shownRoots.isEmpty else { return 0 }
        guard item != nil else { return shownRoots.count }
        return node(item)?.children.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let parent = item as? MEAOutlineRow else { return row([index]) }
        return row(parent.path + [index])
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        node(item)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        motion.shouldExpand(item)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        motion.shouldCollapse(item)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        motion.itemDidExpand(notification.userInfo?["NSObject"])
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        guard let node = node(item), let identifier = tableColumn?.identifier
        else { return nil }
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self)
            as? NSTableCellView
            ?? ToolPanelTable.makeCell(identifier: identifier,
                                       warning: identifier == Column.name,
                                       badges: identifier == Column.name)
        cell.textField?.stringValue = text(for: node, in: identifier)
        // The row's problem and badges sit in the column the row is named by.
        if identifier == Column.name {
            ToolPanelTable.dress(cell, with: node.marks)
        }
        cell.textField?.font = identifier == Column.summary && node.subtitle.hasPrefix("0x")
            ? ToolPanelFont.monospacedDigits()
            : ToolPanelFont.body()
        // A section that holds nothing reads grey — the whole row, name
        // included: it is a place in the layout rather than something to go and
        // look at. Greying the value alone left the row reading as loud as a
        // real one, with the quiet half looking like a rendering slip rather
        // than a statement about the section.
        cell.textField?.textColor = node.isEmptySection
            ? .secondaryLabelColor
            : .labelColor
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.makeView(withIdentifier: Self.rowViewIdentifier, owner: self)
            as? ToolPanelRowView ?? {
                let created = ToolPanelRowView()
                created.identifier = Self.rowViewIdentifier
                return created
            }()
        rowView.showsMarkings = legend.showsMarkings
        rowView.marks = node(item)?.marks ?? .none
        return rowView
    }

    /// The row views on screen, given their rail again: reloading the cells
    /// does not reach a row view, and the switch changes every row at once.
    private func updateRowMarks() {
        outline.enumerateAvailableRowViews { rowView, row in
            guard let rowView = rowView as? ToolPanelRowView else { return }
            rowView.showsMarkings = legend.showsMarkings
            rowView.marks = node(outline.item(atRow: row))?.marks ?? .none
        }
    }

    private func text(
        for node: MEANode, in column: NSUserInterfaceItemIdentifier
    ) -> String {
        column == Column.summary ? node.subtitle : node.title
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isShowingState else { return }
        let row = outline.selectedRow
        let path = row >= 0 ? (outline.item(atRow: row) as? MEAOutlineRow)?.path : nil
        if outline.isHandlingClick { onWillChoose?() }
        onSelect?(path)
    }

    /// A double-click opens the row's bytes in a fragment panel, as a
    /// double-click on a UEFI Structure row does. A group row expands and
    /// collapses as it always has, and opens nothing.
    @objc private func rowDoubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let path = (outline.item(atRow: row) as? MEAOutlineRow)?.path else { return }
        onOpen?(path)
    }
}

/// One row of the tree: the node at `path` in the tree the outline holds. A class,
/// because an outline knows its rows by identity.
final class MEAOutlineRow: NSObject {
    let path: [Int]

    init(_ path: [Int]) {
        self.path = path
    }
}

/// The tree, with no behaviour past NSOutlineView's — kept as its own subclass
/// so a future context menu (like the UEFI tool's Fix Checksum) has a home.
private final class MEOutlineView: ToolPanelOutlineView {}
